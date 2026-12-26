import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/recently_deleted.dart';
import '../../core/db/database.dart';
import '../../core/format.dart';
import '../../core/live_column.dart';
import '../../core/load_banner.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import '../ai/ai_access_page.dart';
import '../ai/ai_service.dart';
import '../ai/claude_code.dart' show ClaudePlanUnavailable;
import '../claude/claude_bridge.dart';

import 'package:url_launcher/url_launcher.dart';

import 'offers.dart';
import 'shelf_prices.dart';
import 'shopping_model.dart';

import 'package:hub/core/snack.dart';

/// One list for everything, grouped by the shop where each item is cheapest.
class ShoppingPage extends StatefulWidget {
  const ShoppingPage({super.key, this.title});

  /// Replaces the plain "Shopping" title, as Lists does with its To-do, Notes and Shopping switch.
  final Widget? title;

  @override
  State<ShoppingPage> createState() => _ShoppingPageState();
}

class _ShoppingPageState extends State<ShoppingPage> with WidgetsBindingObserver, ClaudeAnswerWatcher {
  final _input = TextEditingController();
  final _focus = FocusNode();

  /// False where Ember knows no shops: then there is only the list by aisle.
  late final bool _shops = shopsKnown(context.settingsOnce);
  late bool _byShop = _shops && context.settings.raw('shopping.view') != 'aisle';
  bool _checking = false;
  List<ShoppingItem> _items = const [];

  /// The rows behind each line, by the id of the first: more than one when the same thing came from two devices.
  Map<int, List<ShoppingItem>> _rows = const {};

  /// Why the last price check reached neither price source; shown as a banner until a check works.
  Object? _priceError;

  @override
  String get answerQuestion => "Use Claude's prices from your clipboard?";

  @override
  Future<void> onClaudeAnswer(String text) => _applyPlan(text, _items);

  @override
  void dispose() {
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    // Clear first so a second Enter while this saves cannot add the same items again.
    final text = _input.text;
    _input.clear();
    try {
      await _put(parseShoppingInput(text));
    } catch (e) {
      debugPrint('Shopping: $e');
      if (!mounted) return;
      // Nothing was added: the words go back in the box, before anything typed since.
      _input.text = [text, _input.text].where((t) => t.trim().isNotEmpty).join(', ');
      ScaffoldMessenger.of(context)
          .showOnly(const SnackBar(persist: false, content: Text('Could not add that. Try again.')));
    }
    if (mounted) _focus.requestFocus();
  }

  Future<void> _put(List<(String, String)> items) async {
    if (items.isEmpty) return;
    final db = context.db;
    final settings = context.settings;
    final cheapest = cheapestMap(settings);
    final remembered = rememberedStores(settings);
    final there = <String>[];
    // All of them or none, and one redraw of the list.
    await db.transaction(() async {
      final open = {
        for (final i in await db.select(db.shoppingItems).get())
          if (!i.done) shoppingKey(i.name),
      };
      for (final (name, qty) in items) {
        // Once is enough; with an amount it is more of the same.
        if (!open.add(shoppingKey(name)) && qty.isEmpty) {
          there.add(name);
          continue;
        }
        await db.addShoppingItem(
          name,
          quantity: qty,
          category: categorize(name),
          store: suggestStore(name, cheapest, remembered),
        );
      }
    });
    await countUsualItems(settings, [
      for (final (name, _) in items)
        if (!there.contains(name)) name,
    ]);
    if (there.isEmpty || !mounted) return;
    ScaffoldMessenger.of(context).showOnly(
      SnackBar(
        persist: false,
        content: Text(
          there.length == 1 ? '${there.first} is already on the list' : '${there.length} are already on the list',
        ),
      ),
    );
  }

  /// A tap on something bought before: it goes on the list and takes the place of the letters typed for it.
  Future<void> _addUsual(String name) async {
    HapticFeedback.selectionClick();
    _input.text = withoutLastPart(_input.text);
    await _put([(name, '')]);
    if (mounted) setState(() {});
  }

  void _show(bool byShop) {
    setState(() => _byShop = byShop);
    context.settings.setRaw('shopping.view', byShop ? 'shop' : 'aisle', quiet: true);
  }

  Future<void> _sortAll(List<ShoppingItem> items) async {
    final db = context.db;
    final cheapest = cheapestMap(context.settings);
    final remembered = rememberedStores(context.settings);
    for (final i in items.where((i) => !i.done)) {
      await db.updateShoppingItem(
        i.id,
        category: categorize(i.name),
        store: suggestStore(i.name, cheapest, remembered),
      );
    }
    if (!mounted) return;
    setState(() => _byShop = true);
    ScaffoldMessenger.of(context)
        .showOnly(const SnackBar(persist: false, content: Text('Sorted by the cheapest shop for each item')));
  }

  /// Real offers first: this week's folder deals from PrijsProfeet move each item to the chain where it is on offer
  /// cheapest. Whatever no chain has on offer goes to the AI's guess, or stays at its usual shop. Pull to refresh
  /// passes [askAi] false: it updates the offers and prices only, and Ask Claude stays a tap on the message.
  Future<void> _bestPrices(List<ShoppingItem> items, {bool askAi = true}) async {
    final open = items.where((i) => !i.done).toList();
    if (open.isEmpty || _checking) return;
    final db = context.db;
    final settings = context.settings;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _checking = true);
    messenger.showOnly(const SnackBar(persist: false, content: Text('Comparing prices at Dutch supermarkets')));
    final api = PrijsProfeet();
    // This week's offers and the regular shelf prices, side by side; either one alone is still useful.
    final (dealsResult, shelfResult) = await (
      fetchOffers(api, open.map((i) => i.name).toList()).then<Object>((v) => v, onError: (Object e) => e),
      ShelfPrices.compareAll(open.map((i) => dutchQuery(i.name))).then<Object>((v) => v, onError: (Object e) => e),
    ).wait;
    api.close();
    final deals = dealsResult is Map<String, Offer?> ? dealsResult : null;
    final shelf = shelfResult is Map<String, List<ShelfMatch>> ? shelfResult : null;
    if (deals == null && shelf == null) {
      // No connection to either, or both are down: the AI check still works. The banner says what went wrong.
      if (mounted) {
        setState(() {
          _checking = false;
          _priceError = dealsResult;
        });
      }
      messenger.removeCurrentSnackBar();
      if (!askAi || !mounted) return;
      await _askClaude(items);
      return;
    }
    final found = <String, Offer?>{
      for (final i in open)
        i.name.trim().toLowerCase(): betterOf(
          deals?[i.name.trim().toLowerCase()],
          shelf?[dutchQuery(i.name)] ?? const [],
        ),
    };
    final offers = savedOffers(settings);
    final rest = <ShoppingItem>[];
    final usual = <String, String>{};
    for (final i in open) {
      final key = i.name.trim().toLowerCase();
      final o = found[key];
      if (o == null) {
        offers.remove(key);
        rest.add(i);
        continue;
      }
      offers[key] = o;
      await db.updateShoppingItem(i.id, store: o.store);
      // This week's offer is no reason to put the item there next month too.
      if (!o.onOffer) usual[i.name] = o.store;
    }
    await rememberStores(settings, usual);
    await saveOffers(settings, offers);
    if (!mounted) return;
    setState(() {
      _checking = false;
      _byShop = true;
      _priceError = null;
    });
    final priced = open.length - rest.length;
    final ai = AiSetup(settings);
    if (askAi && rest.isNotEmpty && await ai.apiReady()) {
      await _askClaude(rest, offersFound: priced);
      return;
    }
    messenger
      ..removeCurrentSnackBar()
      ..showOnly(
        SnackBar(
          persist: false,
          content: Text(
            priced == 0
                ? 'No prices found for your list'
                : 'Moved $priced to their cheapest shop${rest.isEmpty ? '' : '; the rest stay where they were'}',
          ),
          action: rest.isEmpty ? null : SnackBarAction(label: 'Ask Claude', onPressed: () => _askClaude(rest)),
        ),
      );
  }

  /// Checks prices in the app on your API key, or hands the list to the Claude app.
  Future<void> _askClaude(List<ShoppingItem> items, {int offersFound = 0}) async {
    final open = items.where((i) => !i.done).map((i) => i.quantity.isEmpty ? i.name : '${i.name} (${i.quantity})');
    if (open.isEmpty || _checking) return;
    final settings = context.settings;
    final messenger = ScaffoldMessenger.of(context);
    if (!await mayHandOver(context, 'shopping', 'this list') || !mounted) return;
    final city = shoppingCity(settings);
    final prompt = shoppingPrompt(open.toList(), city);
    final ai = AiSetup(settings);
    if (!await ai.apiReady()) {
      if (mounted) await askClaude(prompt);
      return;
    }
    setState(() => _checking = true);
    messenger
      ..removeCurrentSnackBar()
      ..showOnly(
        SnackBar(
          persist: false,
          content: Text('${offersFound > 0 ? '$offersFound on offer. ' : ''}Checking the rest with ${ai.modelName}'),
        ),
      );
    try {
      final reply = await ai.ask([AiMessage('user', prompt)], maxTokens: 1024);
      await _applyPlan(reply.text, items);
    } on ClaudePlanUnavailable catch (e) {
      // Claude Code could not be reached: hand the list to the Claude app.
      if (mounted) await askClaude(prompt);
      messenger
        ..removeCurrentSnackBar()
        ..showOnly(SnackBar(persist: false, content: Text('${e.note}. The list is on your clipboard.')));
    } on AiException catch (e) {
      messenger
        ..removeCurrentSnackBar()
        ..showOnly(SnackBar(persist: false, content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _pasteAnswer(List<ShoppingItem> items) async {
    final clip = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    if (!mounted) return;
    final c = TextEditingController(text: clip);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text("Claude's answer"),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: c,
            maxLines: 10,
            minLines: 5,
            decoration: const InputDecoration(hintText: 'Paste the reply here (pasta → Albert Heijn …)'),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Apply')),
        ],
      ),
    );
    if (ok == true) await _applyPlan(c.text, items);
  }

  /// Moves each item to the shop named in [text] ("pasta → Lidl" lines).
  Future<void> _applyPlan(String text, List<ShoppingItem> items) async {
    if (!mounted) return;
    final db = context.db;
    final settings = context.settings;
    final messenger = ScaffoldMessenger.of(context);
    final plan = parseStorePlan(text, items.map((i) => i.name));
    for (final i in items) {
      final store = plan[i.name.trim().toLowerCase()];
      if (store == null) continue;
      await db.updateShoppingItem(i.id, store: store);
      await rememberStore(settings, i.name, store);
    }
    if (mounted) setState(() => _byShop = true);
    messenger
      ..removeCurrentSnackBar()
      ..showOnly(
        SnackBar(
          persist: false,
          content: Text(
            plan.isEmpty ? 'Could not read any shops in that text' : 'Moved ${plan.length} items to their shops',
          ),
        ),
      );
  }

  Future<void> _edit(ShoppingItem item) async {
    final db = context.db;
    final settings = context.settings;
    // Changing a line that stands for two rows makes it one: this one, with what the line says.
    final rows = _rows[item.id] ?? [item];
    final name = TextEditingController(text: item.name);
    final qty = TextEditingController(text: item.quantity);
    var store = item.store;
    final result = await showSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(
        // Scrolls, so the shops and Save stay reachable above the keyboard on a small phone.
        builder: (context, setSheet) => SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: TextField(
                      controller: name,
                      decoration: const InputDecoration(labelText: 'Item'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: qty,
                      decoration: const InputDecoration(labelText: 'How many'),
                    ),
                  ),
                ],
              ),
              if (_shops) ...[
                const SizedBox(height: 16),
                const SectionLabel('Buy at'),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final s in knownStores.keys)
                      ChoiceChip(
                        showCheckmark: false,
                        avatar: CircleAvatar(radius: 5, backgroundColor: storeColor(s)),
                        label: Text(s),
                        selected: store == s,
                        onSelected: (v) => setSheet(() => store = v ? s : ''),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Ember remembers this shop for "${item.name}" next time.',
                  style: TextStyle(color: Palette.of(context).muted, fontSize: 13),
                ),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  TextButton(onPressed: () => Navigator.pop(context, 'delete'), child: const Text('Delete')),
                  const Spacer(),
                  FilledButton(onPressed: () => Navigator.pop(context, 'save'), child: const Text('Save')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (result == 'delete') {
      if (mounted) await _removeLine(context, rows);
    }
    // Swiping the sheet away keeps the changes too, the same as Save.
    final changed = name.text.trim() != item.name || qty.text.trim() != item.quantity || store != item.store;
    if ((result == 'save' || (result == null && changed)) && name.text.trim().isNotEmpty) {
      await db.transaction(() async {
        if (changed) {
          for (final r in rows.skip(1)) {
            await db.deleteShoppingItem(r.id);
          }
        }
        await db.updateShoppingItem(
          item.id,
          name: name.text.trim(),
          quantity: changed ? qty.text.trim() : null,
          store: store,
          category: categorize(name.text),
        );
      });
      if (store.isNotEmpty && store != item.store) await rememberStore(settings, name.text, store);
    }
  }

  Future<void> _copyList(List<ShoppingItem> openItems) async {
    final text = formatShoppingList(openItems);
    final messenger = ScaffoldMessenger.of(context);
    if (text.isEmpty) {
      messenger.showOnly(const SnackBar(persist: false, content: Text('Nothing left to buy')));
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    messenger.showOnly(const SnackBar(persist: false, content: Text('Shopping list copied')));
  }

  @override
  Widget build(BuildContext context) {
    final db = context.db;
    final p = Palette.of(context);
    return WatchBuilder<List<ShoppingItem>>(
      watch: () => db.watchShopping(),
      builder: (context, snap) {
        final items = snap.data ?? const <ShoppingItem>[];
        _items = items;
        final lines = shoppingLines(items);
        _rows = {for (final l in lines) l.item.id: l.rows};
        final open = [
          for (final l in lines)
            if (!l.item.done) l.item,
        ];
        final bought = [
          for (final l in lines)
            if (l.item.done) l.item,
        ];
        final groups = <String, List<ShoppingItem>>{};
        for (final i in open) {
          final key = _byShop
              ? (i.store.isEmpty ? 'Anywhere' : i.store)
              : (i.category.isEmpty ? otherCategory : i.category);
          (groups[key] ??= []).add(i);
        }
        // In the order you walk past them, also within one shop.
        for (final g in groups.values) {
          g.sort((a, b) {
            final by = aisleRank(a.category).compareTo(aisleRank(b.category));
            return by != 0 ? by : a.id.compareTo(b.id);
          });
        }
        // The shop with most on the list first. What is in the basket counts too, so shops stay put while you tick.
        final sizes = <String, int>{};
        for (final i in items) {
          sizes[i.store] = (sizes[i.store] ?? 0) + 1;
        }
        final keys = groups.keys.toList()
          ..sort((a, b) {
            if (!_byShop) return aisleRank(a).compareTo(aisleRank(b));
            if (a == 'Anywhere') return 1;
            if (b == 'Anywhere') return -1;
            final by = (sizes[b] ?? 0).compareTo(sizes[a] ?? 0);
            return by != 0 ? by : a.compareTo(b);
          });
        return Scaffold(
          appBar: HubBar(
            title: widget.title ?? const Text('Shopping'),
            actions: [
              IconButton(tooltip: 'Copy list', icon: const Icon(Icons.copy_outlined), onPressed: () => _copyList(open)),
              if (_shops)
                IconButton(
                  tooltip: 'Which shop for what',
                  icon: const Icon(Icons.tune_rounded),
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ShopRulesPage())),
                ),
              PopupMenuButton<String>(
                onSelected: (v) async {
                  if (v == 'sort') await _sortAll(items);
                  if (v == 'claude') await _bestPrices(items);
                  if (v == 'paste') await _pasteAnswer(items);
                  if (v == 'clear' && context.mounted) await clearBasket(context);
                  if (v == 'copy') await _copyList(open);
                },
                itemBuilder: (_) => [
                  if (_shops) ...const [
                    PopupMenuItem(value: 'sort', child: Text('Sort by cheapest shop')),
                    PopupMenuItem(value: 'claude', child: Text('Check prices')),
                    PopupMenuItem(value: 'paste', child: Text("Use Claude's answer")),
                  ],
                  const PopupMenuItem(value: 'copy', child: Text('Copy list')),
                  const PopupMenuItem(value: 'clear', child: Text('Clear bought items')),
                ],
              ),
              const SizedBox(width: 4),
            ],
          ),
          // Pull down to check this week's offers and prices again, the same as Best prices without the AI.
          body: RefreshIndicator(
            onRefresh: () => _bestPrices(items, askAi: false),
            notificationPredicate: (n) => _shops && defaultScrollNotificationPredicate(n),
            child: ListView(
              primary: true,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
              children: [
                RepaintBoundary(
                  child: ContentWidth(
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                        child: Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _input,
                                focusNode: _focus,
                                textCapitalization: TextCapitalization.sentences,
                                textInputAction: TextInputAction.done,
                                onSubmitted: (_) => _add(),
                                decoration: const InputDecoration(
                                  hintText: 'pasta, deodorant, 2x toilet paper',
                                  border: InputBorder.none,
                                  enabledBorder: InputBorder.none,
                                  focusedBorder: InputBorder.none,
                                  filled: false,
                                ),
                              ),
                            ),
                            IconButton.filled(
                              tooltip: 'Add to the list',
                              onPressed: _add,
                              icon: const Icon(Icons.add_rounded),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                ContentWidth(
                  child: ValueListenableBuilder(
                    valueListenable: _input,
                    builder: (context, typed, _) {
                      final names = suggestItems(usualItems(context.settings), typed.text, open.map((i) => i.name));
                      if (names.isEmpty) return const SizedBox(width: double.infinity);
                      return SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.only(top: 8),
                        child: Row(
                          children: [
                            for (final n in names)
                              Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: ActionChip(
                                  avatar: Icon(Icons.add_rounded, size: 16, color: p.muted),
                                  label: Text(n),
                                  tooltip: 'Add $n',
                                  onPressed: () => _addUsual(n),
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 10),
                if (_shops)
                  ContentWidth(
                    // Full width, so the toggle lines up with the list's left edge and Best prices sits on the right
                    // (ContentWidth centres whatever is narrower than the page).
                    child: SizedBox(
                      width: double.infinity,
                      child: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          PillToggle<bool>(
                            dense: true,
                            options: const [(true, 'By shop'), (false, 'By aisle')],
                            value: _byShop,
                            onChanged: _show,
                          ),
                          if (open.isNotEmpty)
                            TextButton.icon(
                              onPressed: _checking ? null : () => _bestPrices(items, askAi: false),
                              icon: _checking
                                  ? const SizedBox.square(
                                      dimension: 16,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    )
                                  : const Icon(Icons.sell_outlined, size: 18),
                              label: const Text('Check prices'),
                            ),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(height: 6),
                if (_priceError != null && open.isNotEmpty)
                  StaleBanner(
                    what: 'prices',
                    error: _priceError!,
                    loadedAt: offersCheckedAt(context.settings),
                    onRetry: _checking ? null : () => _bestPrices(_items, askAi: false),
                    padding: const EdgeInsets.only(top: 4, bottom: 4),
                  ),
                // Made anew when the sorting changes: rows then move between groups, and sliding them all says nothing.
                LiveColumn(
                  key: ValueKey((_byShop, snap.hasData)),
                  children: [
                    if (items.isEmpty)
                      EmptyState(
                        key: const ValueKey('empty'),
                        icon: Icons.shopping_basket_outlined,
                        title: 'Nothing to buy',
                        message: _shops
                            ? 'Type everything in one go, separated by commas. Ember puts each item under the shop '
                                  'where it is usually cheapest, and you can ask Claude to check.'
                            : 'Type everything in one go, separated by commas. Ember sorts it the way you walk '
                                  'through the shop.',
                        action: OutlinedButton(onPressed: _focus.requestFocus, child: const Text('Add something')),
                      ),
                    for (final k in keys)
                      ContentWidth(
                        key: ValueKey('group $k'),
                        child: Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Padding(
                                padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
                                child: Row(
                                  children: [
                                    if (_byShop)
                                      CircleAvatar(radius: 6, backgroundColor: storeColor(k))
                                    else
                                      Icon(categoryIcon(k), size: 18, color: p.muted),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        k,
                                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: p.muted),
                                      ),
                                    ),
                                    Text(
                                      '${groups[k]!.length}',
                                      style: TextStyle(color: p.muted, fontWeight: FontWeight.w600),
                                    ),
                                  ],
                                ),
                              ),
                              GroupCard(
                                indent: 64,
                                live: true,
                                children: [
                                  for (final i in groups[k]!)
                                    _ItemTile(
                                      key: ValueKey(i.id),
                                      item: i,
                                      rows: _rows[i.id]!,
                                      byShop: _byShop,
                                      onEdit: () => _edit(i),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    // Both sources ask for a visible credit wherever their prices show.
                    ...() {
                      final saved = offersNow(context.settings);
                      final shown = [
                        for (final i in open)
                          if (saved[i.name.trim().toLowerCase()] case final o? when o.store == i.store && !_ended(o)) o,
                      ];
                      return [
                        for (final (on, label, site) in [
                          (true, PrijsProfeet.credit, PrijsProfeet.site),
                          (false, ShelfPrices.credit, ShelfPrices.site),
                        ])
                          if (shown.any((o) => o.onOffer == on))
                            ContentWidth(
                              key: ValueKey(site),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: TextButton(
                                  onPressed: () => launchUrl(Uri.parse(site), mode: LaunchMode.externalApplication),
                                  child: Text(label, style: TextStyle(color: p.muted, fontSize: 13)),
                                ),
                              ),
                            ),
                      ];
                    }(),
                    if (bought.isNotEmpty)
                      ContentWidth(
                        key: const ValueKey('bought'),
                        child: Padding(
                          padding: const EdgeInsets.only(top: 16),
                          child: GroupSection(
                            title: 'In the basket · ${bought.length}',
                            trailing: TextButton(onPressed: () => clearBasket(context), child: const Text('Clear')),
                            indent: 64,
                            live: true,
                            children: [
                              for (final i in bought)
                                _ItemTile(
                                  key: ValueKey(i.id),
                                  item: i,
                                  rows: _rows[i.id]!,
                                  byShop: _byShop,
                                  onEdit: () => _edit(i),
                                ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

bool _ended(Offer o) => o.until != null && dateOnly(o.until!).isBefore(dateOnly(DateTime.now()));

Future<void> _tickLine(AppDatabase db, List<ShoppingItem> rows, bool done) => db.transaction(() async {
  for (final r in rows) {
    await db.updateShoppingItem(r.id, done: done);
  }
});

Future<void> _removeLine(BuildContext context, List<ShoppingItem> rows) async {
  final db = context.db;
  final messenger = ScaffoldMessenger.of(context);
  final gone = await db.deletedBy(() async {
    for (final r in rows) {
      await db.deleteShoppingItem(r.id);
    }
  });
  messenger.showOnly(
    SnackBar(
      persist: false,
      content: Text('${rows.first.name} removed'),
      action: SnackBarAction(label: 'Undo', onPressed: () => db.bringBackAll(gone)),
    ),
  );
}

class _ItemTile extends StatelessWidget {
  const _ItemTile({super.key, required this.item, required this.rows, required this.byShop, required this.onEdit});
  final ShoppingItem item;

  /// What it stands for, as in [ShoppingLine].
  final List<ShoppingItem> rows;
  final bool byShop;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final db = context.db;
    // This week's offer, while it runs and while the item is still at that shop.
    final saved = item.done ? null : offersNow(context.settings)[item.name.trim().toLowerCase()];
    final offer = saved != null && saved.store == item.store && !_ended(saved) ? saved : null;
    return Dismissible(
      key: ValueKey('shop-${item.id}'),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        color: p.danger,
        child: Icon(Icons.delete_outline_rounded, color: textOn(p.danger)),
      ),
      onDismissed: (_) => _removeLine(context, rows),
      child: Ticked(
        value: item.done,
        builder: (context, done, ask) => Press(
          child: ListTile(
            dense: true,
            leading: Checkbox(
              shape: const CircleBorder(),
              value: done,
              onChanged: (v) {
                HapticFeedback.selectionClick();
                ask();
                _tickLine(db, rows, v ?? false);
              },
            ),
            title: Text(
              item.name,
              style: TextStyle(
                fontSize: 15.5,
                decoration: done ? TextDecoration.lineThrough : null,
                color: done ? p.muted : null,
              ),
            ),
            subtitle: Text(
              [
                if (offer != null) offer.describe('EUR'),
                // The product it was matched to, so a wrong match is easy to spot.
                if (offer != null && offer.product.isNotEmpty) offer.product,
                if (item.quantity.isNotEmpty) item.quantity,
                if (byShop && item.category.isNotEmpty && item.category != otherCategory) item.category,
                if (!byShop && item.store.isNotEmpty) item.store,
              ].join(' · '),
              style: TextStyle(color: p.muted, fontSize: 13),
            ),
            trailing: IconButton(
              tooltip: 'Change',
              icon: Icon(Icons.storefront_outlined, color: p.muted, size: 20),
              onPressed: onEdit,
            ),
            onTap: () {
              ask();
              _tickLine(db, rows, !item.done);
            },
            onLongPress: onEdit,
          ),
        ),
      ),
    );
  }
}

/// Which shop is cheapest for each kind of item, and the city Claude should think about.
class ShopRulesPage extends StatefulWidget {
  const ShopRulesPage({super.key});

  @override
  State<ShopRulesPage> createState() => _ShopRulesPageState();
}

class _ShopRulesPageState extends State<ShopRulesPage> {
  late Map<String, String> _map = cheapestMap(context.settings);
  late final _city = TextEditingController(text: shoppingCity(context.settings));

  @override
  void dispose() {
    _city.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final settings = context.settings;
    return Scaffold(
      appBar: HubBar(
        title: const Text('Cheapest shops'),
        actions: [
          TextButton(
            onPressed: () async {
              setState(() => _map = {...defaultCheapest});
              await saveCheapestMap(settings, _map);
            },
            child: const Text('Reset'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
        children: [
          ContentWidth(
            child: Text(
              'New items go to the shop set here for their kind, unless you moved that item before. '
              '"Check prices" looks up this week\'s shelf prices and offers. To ask Ember about it, use the main chat.',
              style: TextStyle(color: p.muted),
            ),
          ),
          const SizedBox(height: 12),
          ContentWidth(
            child: Card(
              child: Column(
                children: [
                  for (final c in [...shopCategories.map((c) => c.name), otherCategory])
                    ListTile(
                      leading: Icon(categoryIcon(c)),
                      title: Text(c),
                      trailing: DropdownButton<String>(
                        value: knownStores.containsKey(_map[c]) ? _map[c] : null,
                        underline: const SizedBox.shrink(),
                        items: [for (final s in knownStores.keys) DropdownMenuItem(value: s, child: Text(s))],
                        onChanged: (v) async {
                          if (v == null) return;
                          setState(() => _map[c] = v);
                          await saveCheapestMap(settings, _map);
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          ContentWidth(
            child: TextField(
              controller: _city,
              decoration: const InputDecoration(labelText: 'Your city, for Claude'),
              // Quiet: a loud write would redraw every open screen on each letter.
              onChanged: (v) => settings.setRaw('shopping.city', v.trim(), quiet: true),
            ),
          ),
        ],
      ),
    );
  }
}

/// Takes what is in the basket off the list, with Undo.
Future<void> clearBasket(BuildContext context) async {
  final db = context.db;
  final messenger = ScaffoldMessenger.of(context);
  final gone = await db.deletedBy(db.clearBoughtShopping);
  if (gone.isEmpty) return;
  messenger.showOnly(
    SnackBar(
      persist: false,
      content: Text('${gone.length} ${gone.length == 1 ? 'item' : 'items'} cleared'),
      action: SnackBarAction(label: 'Undo', onPressed: () => db.bringBackAll(gone)),
    ),
  );
}
