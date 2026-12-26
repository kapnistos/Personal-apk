import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/db/database.dart';
import '../../core/first_start.dart' show startCountryKey;
import '../../core/fold.dart';
import '../../core/format.dart';
import '../../core/settings.dart';

const shoppingColor = Color(0xFF2F8F5B);

/// Shops Hub knows, with a colour for each.
const knownStores = {
  'Albert Heijn': 0xFF00A0E2,
  'Lidl': 0xFF0050AA,
  'Aldi': 0xFF1E3A8A,
  'Jumbo': 0xFFE8B500,
  'Plus': 0xFF6BA539,
  'Dirk': 0xFFD7141A,
  'Kruidvat': 0xFFE2001A,
  'Etos': 0xFF0B7A75,
  'Action': 0xFF0067B1,
  'HEMA': 0xFFC8102E,
  'Hollandse markt': 0xFF8A5A44,
  'Hoogvliet': 0xFF1B9E3E,
  'Vomar': 0xFFE30613,
  'DekaMarkt': 0xFFE2001A,
  'Ekoplaza': 0xFF6BA539,
  'Spar': 0xFF00843D,
  'Coop': 0xFFF39200,
  'Poiesz': 0xFF005AA0,
  'Nettorama': 0xFFFFCC00,
  'MCD': 0xFF0067B1,
  "Boon's Markt": 0xFFE30613,
};

Color storeColor(String store) => Color(knownStores[store] ?? 0xFF5F6B7A);

class ShopCategory {
  const ShopCategory(this.name, this.icon, this.words);
  final String name;
  final IconData icon;

  /// Words that put an item in this category ("deo" matches "deodorant").
  final List<String> words;
}

/// Categories with the words that belong to them. [categorize] says which word decides.
const shopCategories = [
  ShopCategory('Personal care', Icons.spa_outlined, [
    'deo',
    'shampoo',
    'conditioner',
    'toothpaste',
    'tandpasta',
    'toothbrush',
    'razor',
    'scheermes',
    'shaving',
    'soap',
    'zeep',
    'shower',
    'douche',
    'lotion',
    'face cream',
    'sunscreen',
    'vitamin',
    'plaster',
    'pleister',
    'floss',
    'makeup',
    'mascara',
    'cotton',
    'wattenschijf',
    'hair',
    'gel',
    'paracetamol',
    'ibuprofen',
    'condom',
    'tampon',
    'pads',
    'contact lens',
    'lens',
    'mouthwash',
    'mondwater',
    'perfume',
    'parfum',
  ]),
  ShopCategory('Paper & cleaning', Icons.cleaning_services_outlined, [
    'toilet',
    'wc papier',
    'wcpapier',
    'kitchen roll',
    'keukenrol',
    'tissue',
    'napkin',
    'servet',
    'detergent',
    'wasmiddel',
    'laundry',
    'softener',
    'wasverzachter',
    'dish',
    'afwas',
    'sponge',
    'spons',
    'bleach',
    'cleaner',
    'schoonmaak',
    'trash bag',
    'vuilniszak',
    'garbage',
    'foil',
    'folie',
    'baking paper',
    'bakpapier',
    'dishwasher',
    'vaatwas',
    'dish soap',
    'paper towel',
  ]),
  ShopCategory('Home & other', Icons.home_repair_service_outlined, [
    'batter',
    'lamp',
    'bulb',
    'candle',
    'kaars',
    'storage',
    'box',
    'hanger',
    'charger',
    'cable',
    'kabel',
    'tape',
    'glue',
    'lijm',
    'notebook',
    'pens',
    'gift',
    'cadeau',
    'plant',
    'towel',
    'handdoek',
  ]),
  ShopCategory('Fruit & veg', Icons.eco_outlined, [
    'apple',
    'appel',
    'banana',
    'banaan',
    'orange',
    'sinaas',
    'lemon',
    'citroen',
    'grape',
    'druif',
    'berry',
    'bes',
    'tomato',
    'tomaat',
    'cucumber',
    'komkommer',
    'onion',
    'ui',
    'garlic',
    'knoflook',
    'potato',
    'aardappel',
    'carrot',
    'wortel',
    'pepper',
    'paprika',
    'lettuce',
    'sla',
    'spinach',
    'spinazie',
    'broccoli',
    'mushroom',
    'champignon',
    'avocado',
    'zucchini',
    'courgette',
    'herb',
    'kruiden',
    'fruit',
    'veg',
    'groente',
    'salad',
    'eggplant',
    'aubergine',
    'radish',
    'radijs',
    'melon',
    'meloen',
    'pineapple',
    'ananas',
    'green beans',
    'sperziebonen',
  ]),
  ShopCategory('Dairy & eggs', Icons.egg_outlined, [
    'milk',
    'melk',
    'yog',
    'kwark',
    'cheese',
    'kaas',
    'feta',
    'butter',
    'boter',
    'cream',
    'room',
    'egg',
    'ei',
  ]),
  ShopCategory('Meat & fish', Icons.set_meal_outlined, [
    'chicken',
    'kip',
    'beef',
    'rund',
    'pork',
    'varken',
    'mince',
    'gehakt',
    'sausage',
    'worst',
    'bacon',
    'spek',
    'ham',
    'fish',
    'vis',
    'salmon',
    'zalm',
    'tuna',
    'tonijn',
    'shrimp',
    'garnaal',
    'meat',
    'vlees',
    'turkey',
    'steak',
    'biefstuk',
    'burger',
  ]),
  ShopCategory('Bakery', Icons.bakery_dining_outlined, [
    'bread',
    'brood',
    'croissant',
    'bun',
    'bolletje',
    'wrap',
    'tortilla',
    'pita',
    'bagel',
    'cake',
    'taart',
  ]),
  ShopCategory('Pantry', Icons.kitchen_outlined, [
    'pasta',
    'spaghetti',
    'penne',
    'noodle',
    'rice',
    'rijst',
    'flour',
    'meel',
    'sugar',
    'suiker',
    'salt',
    'zout',
    'oil',
    'olie',
    'vinegar',
    'azijn',
    'sauce',
    'saus',
    'pesto',
    'can',
    'blik',
    'beans',
    'bonen',
    'lentil',
    'linzen',
    'oats',
    'haver',
    'cereal',
    'muesli',
    'granola',
    'honey',
    'honing',
    'jam',
    'peanut',
    'pinda',
    'spice',
    'stock',
    'bouillon',
    'soup',
    'soep',
    'tomato paste',
    'passata',
    'baking soda',
    'baking powder',
    'black pepper',
    'cornflakes',
    'couscous',
    'quinoa',
  ]),
  ShopCategory('Drinks', Icons.local_cafe_outlined, [
    'coffee',
    'koffie',
    'tea',
    'thee',
    'juice',
    'sap',
    'water',
    'cola',
    'soda',
    'beer',
    'bier',
    'wine',
    'wijn',
    'energy',
    'frisdrank',
    'appelsap',
    'sinaasappelsap',
    'coffee beans',
    'koffiebonen',
    'coffee pads',
    'koffiepads',
  ]),
  ShopCategory('Snacks & frozen', Icons.icecream_outlined, [
    'chips',
    'crisps',
    'chocolate',
    'chocola',
    'cookie',
    'koek',
    'biscuit',
    'nuts',
    'noten',
    'candy',
    'snoep',
    'ice',
    'ijs',
    'frozen',
    'diepvries',
    'pizza',
    'popcorn',
    'donut',
    'snack',
  ]),
];

const otherCategory = 'Other';

/// The order you usually walk past them in a shop.
const aisleOrder = [
  'Fruit & veg',
  'Bakery',
  'Meat & fish',
  'Dairy & eggs',
  'Pantry',
  'Snacks & frozen',
  'Drinks',
  'Paper & cleaning',
  'Personal care',
  'Home & other',
  otherCategory,
];

int aisleRank(String category) {
  final i = aisleOrder.indexOf(category);
  return i < 0 ? aisleOrder.length - 1 : i;
}

/// Names whose last word says little about where they are.
const _exceptions = {
  'frozen': 'Snacks & frozen',
  'diepvries': 'Snacks & frozen',
  'ice cream': 'Snacks & frozen',
  'icecream': 'Snacks & frozen',
  'candy': 'Snacks & frozen',
  'candies': 'Snacks & frozen',
  'peanut butter': 'Pantry',
  'pindakaas': 'Pantry',
};

/// Short words only count at the start of a word ("ei" in "eieren" yes, in "reiger" no).
final _categoryWords = [
  for (final c in shopCategories)
    for (final w in c.words) (c.name, RegExp('${w.length <= 3 ? '(?<![a-z])' : ''}${RegExp.escape(w)}')),
];

/// The kind of [item]. The word that ends last decides, as the thing itself comes last in a name: "apple juice" is a
/// drink, "tomato sauce" is not a vegetable. Of two that end together the longer one does: "chocolate" has "cola" in
/// it, and "eggplant" ends in "plant".
String categorize(String item) {
  final s = item.toLowerCase();
  for (final MapEntry(:key, :value) in _exceptions.entries) {
    if (s.contains(key)) return value;
  }
  var kind = otherCategory;
  var end = -1, length = 0;
  for (final (name, word) in _categoryWords) {
    for (final m in word.allMatches(s)) {
      final n = m.end - m.start;
      if (m.end > end || m.end == end && n > length) (kind, end, length) = (name, m.end, n);
    }
  }
  return kind;
}

IconData categoryIcon(String name) =>
    shopCategories.where((c) => c.name == name).firstOrNull?.icon ?? Icons.shopping_basket_outlined;

/// Where each kind of item is usually cheapest in the Netherlands. Change it in the shopping settings.
const defaultCheapest = {
  'Personal care': 'Kruidvat',
  'Paper & cleaning': 'Lidl',
  'Home & other': 'Action',
  'Fruit & veg': 'Lidl',
  'Dairy & eggs': 'Lidl',
  'Meat & fish': 'Albert Heijn',
  'Bakery': 'Albert Heijn',
  'Pantry': 'Albert Heijn',
  'Drinks': 'Lidl',
  'Snacks & frozen': 'Aldi',
  otherCategory: 'Albert Heijn',
};

/// Whether the list is sorted over shops. Ember only knows the Dutch ones, so a new install elsewhere gets a list by
/// aisle and no word about shops or prices. Installs from before the first start keep them.
bool shopsKnown(AppSettings s) => const {null, 'NL'}.contains(s.raw(startCountryKey));

/// The town the AI is asked about. Empty when a new install did not say.
String shoppingCity(AppSettings s) => s.raw('shopping.city') ?? (s.raw(startCountryKey) == null ? 'Eindhoven' : '');

Map<String, String> cheapestMap(AppSettings s) {
  final start = shopsKnown(s) ? defaultCheapest : const <String, String>{};
  final raw = s.raw('shopping.cheapest');
  if (raw == null) return {...start};
  try {
    return {...start, ...(jsonDecode(raw) as Map).cast<String, String>()};
  } catch (_) {
    return {...start};
  }
}

Future<void> saveCheapestMap(AppSettings s, Map<String, String> m) => s.setRaw('shopping.cheapest', jsonEncode(m));

/// Items remembered by name, so "pasta" goes where you last put it.
Map<String, String> rememberedStores(AppSettings s) {
  final raw = s.raw('shopping.remembered');
  if (raw == null) return {};
  try {
    return (jsonDecode(raw) as Map).cast<String, String>();
  } catch (_) {
    return {};
  }
}

Future<void> rememberStore(AppSettings s, String item, String store) => rememberStores(s, {item: store});

Future<void> rememberStores(AppSettings s, Map<String, String> stores) async {
  if (stores.isEmpty) return;
  final m = rememberedStores(s)..addAll({for (final e in stores.entries) e.key.trim().toLowerCase(): e.value});
  await s.setRaw('shopping.remembered', jsonEncode(m));
}

/// What you put on the list before, by name in lower case: the name as typed, how often, and when last.
const usualItemsKey = 'shopping.usual';
const _usualMost = 150;

Map<String, (String, int, DateTime)> usualItems(AppSettings s) {
  try {
    return {
      for (final MapEntry(:key, :value) in (jsonDecode(s.raw(usualItemsKey) ?? '{}') as Map).entries)
        if (value case [final String name, final int times, final int at])
          key as String: (name, times, DateTime.fromMillisecondsSinceEpoch(at)),
    };
  } catch (_) {
    return {};
  }
}

/// Counts [names] as bought once more. What was not on the list for half a year is forgotten.
Future<void> countUsualItems(AppSettings s, Iterable<String> names, {DateTime? now}) async {
  final at = now ?? DateTime.now();
  final all = usualItems(s);
  for (final n in names) {
    final key = n.trim().toLowerCase();
    if (key.isEmpty) continue;
    all[key] = (n.trim(), (all[key]?.$2 ?? 0) + 1, at);
  }
  final since = addDays(at, -183);
  final kept = all.entries.where((e) => e.value.$3.isAfter(since)).toList()
    ..sort((a, b) => b.value.$3.compareTo(a.value.$3));
  await s.setRaw(
    usualItemsKey,
    jsonEncode({
      for (final e in kept.take(_usualMost)) e.key: [e.value.$1, e.value.$2, e.value.$3.millisecondsSinceEpoch],
    }),
    quiet: true,
  );
}

/// What makes two items the same thing to buy: the name, without capitals, accents and spare spaces.
String shoppingKey(String name) => foldText(name.trim()).replaceAll(RegExp(r'\s+'), ' ');

/// One line of the list. "Milk" put on it on the phone and on the laptop comes back from sync as two rows. They stay
/// two (each device taking one away could take both), but are shown, ticked and removed as one.
class ShoppingLine {
  ShoppingLine(this.rows);

  /// The oldest first; it decides the name and the shop.
  final List<ShoppingItem> rows;

  List<int> get ids => [for (final r in rows) r.id];

  /// The first row, with every amount that was asked for.
  late final ShoppingItem item = rows.length == 1 ? rows.first : rows.first.copyWith(quantity: _amounts());

  String _amounts() => [
    for (final r in rows)
      if (r.quantity.trim().isNotEmpty) r.quantity.trim(),
  ].join(' + ');
}

/// [items] with the same thing taken together, in the order they are in. Not in the basket: milk bought last week that
/// is still there is not part of today's, and must not come back with it.
List<ShoppingLine> shoppingLines(List<ShoppingItem> items) {
  final same = <(String, int?), List<ShoppingItem>>{};
  for (final i in items) {
    (same[(shoppingKey(i.name), i.done ? i.id : null)] ??= []).add(i);
  }
  return [
    for (final rows in same.values)
      ShoppingLine(
        rows..sort((a, b) {
          final by = a.createdAt.compareTo(b.createdAt);
          return by != 0 ? by : a.id.compareTo(b.id);
        }),
      ),
  ];
}

/// What to offer while [typed] is in the box: things that start with its last part, or with nothing typed the ones
/// bought at least twice. Most often bought first, without what is on the list already.
List<String> suggestItems(Map<String, (String, int, DateTime)> usual, String typed, Iterable<String> open) {
  final part = foldText(typed.split(_itemGaps).last.trim());
  final there = {for (final o in open) o.trim().toLowerCase()};
  final found = [
    for (final e in usual.entries)
      if (!there.contains(e.key) && (part.isEmpty ? e.value.$2 >= 2 : foldText(e.key).startsWith(part))) e.value,
  ]..sort((a, b) => a.$2 != b.$2 ? b.$2.compareTo(a.$2) : b.$3.compareTo(a.$3));
  return [for (final f in found.take(8)) f.$1];
}

/// [typed] without the part after the last comma, which a suggestion takes the place of.
String withoutLastPart(String typed) {
  final gaps = _itemGaps.allMatches(typed);
  return gaps.isEmpty ? '' : '${typed.substring(0, gaps.last.end)} ';
}

/// The shop to buy [item] at: where you put it before, otherwise the cheapest for its kind.
String suggestStore(String item, Map<String, String> cheapest, Map<String, String> remembered) =>
    remembered[item.trim().toLowerCase()] ?? cheapest[categorize(item)] ?? cheapest[otherCategory] ?? '';

const _amountUnits = r'x|×|kg|kilo|gram|gr|g|liter|l|ml|cl|pcs|stuks|pack|packs';

/// Between two items. The comma of an amount, as in "1,5 l milk", is not one.
final _itemGaps = RegExp(
  r'[;\n]|,(?!(?<=(?<![\d,.])\d+,)\d+\s*(?:' + _amountUnits + r')(?![a-z]))',
  caseSensitive: false,
);

final _amountFirst = RegExp(r'^(\d+(?:[.,]\d+)?\s*(?:' + _amountUnits + r')?)\s+(.+)$', caseSensitive: false);
final _amountLast = RegExp(r'^(.+?)\s+(\d+(?:[.,]\d+)?\s*(?:' + _amountUnits + r'))$', caseSensitive: false);

/// Splits "pasta, 2x toilet paper; deodorant" into names with quantities.
List<(String, String)> parseShoppingInput(String input) {
  final out = <(String, String)>[];
  for (var part in input.split(_itemGaps)) {
    part = part.trim();
    if (part.isEmpty) continue;
    if (_amountFirst.firstMatch(part) case final m?) {
      out.add((m[2]!.trim(), m[1]!.replaceAll(RegExp(r'\s+'), '')));
    } else if (_amountLast.firstMatch(part) case final m?) {
      out.add((m[1]!.trim(), m[2]!.replaceAll(RegExp(r'\s+'), '')));
    } else {
      out.add((part, ''));
    }
  }
  return out;
}

/// Reads Claude's answer: lines like "Pasta → Albert Heijn", "pasta: Lidl", or a
/// shop heading followed by "- item" lines. Returns item name (lower case) to shop.
Map<String, String> parseStorePlan(String text, Iterable<String> items) {
  final names = {for (final i in items) i.trim().toLowerCase(): i};
  final stores = {...knownStores.keys};
  String? heading;
  final out = <String, String>{};
  String? matchStore(String s) {
    final t = s.replaceAll(RegExp(r'[*_#:]'), '').trim().toLowerCase();
    for (final st in stores) {
      if (t == st.toLowerCase() || t.startsWith('${st.toLowerCase()} ') || t.startsWith('${st.toLowerCase()}(')) {
        return st;
      }
    }
    return null;
  }

  String? matchItem(String s) {
    final t = s.replaceAll(RegExp(r'^[\s\-*•\d.)]+'), '').replaceAll(RegExp(r'[*_]'), '').trim().toLowerCase();
    if (names.containsKey(t)) return t;
    for (final n in names.keys) {
      if (t.startsWith(n) || t.contains(n)) return n;
    }
    return null;
  }

  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final split = RegExp(r'\s*(?:→|->|–|—|:|=)\s*').firstMatch(line);
    if (split != null && split.start > 0) {
      final left = line.substring(0, split.start);
      final right = line.substring(split.end);
      final item = matchItem(left);
      final store = matchStore(right.split(RegExp(r'[(,]')).first);
      if (item != null && store != null) {
        out[item] = store;
        continue;
      }
      final headingStore = matchStore(left);
      if (headingStore != null && right.trim().isEmpty) {
        heading = headingStore;
        continue;
      }
    }
    final s = matchStore(line);
    if (s != null) {
      heading = s;
      continue;
    }
    final item = matchItem(line);
    if (item != null && heading != null) out[item] = heading;
  }
  return out;
}

/// The question for Claude: which shop is cheapest for each item right now.
String shoppingPrompt(List<String> items, String city) =>
    '''
I shop in ${city.isEmpty ? 'the' : '$city,'} Netherlands. For each item below, tell me which supermarket or shop is usually cheapest for it right now: Albert Heijn, Lidl, Aldi, Jumbo, Plus, Dirk, Kruidvat, Etos, Action or HEMA. Think of current bonus offers if you know them.

Answer with one line per item, exactly like "item → Shop", and nothing else, so my app can read it.

${items.map((i) => '- $i').join('\n')}
''';

/// Formats unchecked shopping items grouped by aisle/category for sharing or pasting.
/// Returns `''` when nothing is left to buy.
String formatShoppingList(List<ShoppingItem> items) {
  final open = items.where((i) => !i.done).toList();
  if (open.isEmpty) return '';

  final groups = <String, List<ShoppingItem>>{};
  for (final item in open) {
    final category = item.category.trim().isNotEmpty ? item.category.trim() : categorize(item.name);
    (groups[category] ??= []).add(item);
  }

  final keys = groups.keys.toList()
    ..sort((a, b) {
      final by = aisleRank(a).compareTo(aisleRank(b));
      return by != 0 ? by : a.compareTo(b);
    });

  return keys
      .map((k) {
        final lines = groups[k]!
            .map((i) {
              final name = i.name.trim();
              final qty = i.quantity.trim();
              return qty.isEmpty ? '- $name' : '- $name ($qty)';
            })
            .join('\n');
        return '$k\n$lines';
      })
      .join('\n\n');
}
