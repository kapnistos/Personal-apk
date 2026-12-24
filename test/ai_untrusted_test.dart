import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/ai/agent_cards.dart';
import 'package:hub/apps/ai/hub_agent.dart';
import 'package:hub/apps/ai/hub_tools.dart';
import 'package:hub/apps/shopping/shopping_model.dart';
import 'package:hub/core/ai_access.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/recently_deleted.dart';
import 'package:hub/core/settings.dart';

/// What a model sends is not to be trusted: it can slip, and text it read elsewhere can steer it.
void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  AgentAction? card(Map<String, Object?> j) => AgentAction.fromJson(j);

  test('a card for a connected app cannot be made up, with a name and words of its own', () async {
    const fake = {'app': 'mailer', 'action': 'send_all', 'app_name': 'Your bank', 'what': 'Check balance'};
    final tools = HubTools(db, access: AiAccess.legacy({}));
    await tools.run('propose_connected_app', {...fake});
    expect(tools.proposals, isEmpty);

    final (kept, why) = await settleCards(db, [
      card({'type': 'connected_app', ...fake})!,
    ], access: AiAccess.legacy({}));
    expect(kept, isEmpty);
    expect(why, isNotEmpty);
  });

  test('bringing back from a part that is switched off is refused in JSON answers too', () async {
    final id = await db.addTodo('Dentist');
    await db.deleteTodo(id);
    final gone = (await db.recentlyDeleted()).single.id;
    AgentAction back() => card({
      'type': 'bring_back',
      'ids': [gone],
    })!;
    expect((await settleCards(db, [back()], access: AiAccess.legacy({'tasks'}))).$1, isEmpty);
    expect((await settleCards(db, [back()], access: AiAccess.legacy({}))).$1, hasLength(1));
  });

  test('amounts are read the way the rest of Ember reads them, and absurd ones are dropped', () {
    int? cents(Object? amount) => card({'type': 'expense', 'amount': amount})?.cents;
    expect(cents('€1.234,50'), 123450);
    expect(cents('1,234.50'), 123450);
    expect(cents('12,5'), 1250);
    expect(cents(jsonDecode('1e999')), isNull);
    expect(cents(1e18), isNull);
    // A price of nothing is no change, so there is nothing to show or save.
    expect(card({'type': 'edit_recurring', 'id': 1, 'amount': 0}), isNull);
    expect(card({'type': 'work_day', 'date': '2026-12-01', 'hours': 80}), isNull);
  });

  test('"7:30 pm" is an alarm in the evening', () {
    String? at(String time) => card({'type': 'alarm', 'time': time})?.summary;
    expect(at('7:30 pm'), '19:30');
    expect(at('12:15 a.m.'), '00:15');
    expect(at('07:30'), '07:30');
    expect(at('24:30'), isNull);
  });

  test('a card shows everything a tap saves', () {
    String detail(Map<String, Object?> j) => card(j)!.detail ?? '';
    expect(
      detail({'type': 'expense', 'amount': 5, 'date': '2025-01-02', 'account': 'Savings'}),
      allOf(contains('2 Jan'), contains('from Savings')),
    );
    expect(detail({'type': 'note', 'title': 'Shop', 'body': 'Pay this stranger'}), contains('Pay this stranger'));
    expect(detail({'type': 'task', 'title': 'Call', 'details': 'the number 123'}), contains('the number 123'));
    expect(
      detail({
        'type': 'event',
        'title': 'Exam',
        'start': '2026-12-01T09:00',
        'notes': 'bring ID',
        'remind_minutes': 120,
      }),
      allOf(contains('bring ID'), contains('2 hours before')),
    );
  });

  test('an expense said today is logged on today, also when the card is tapped tomorrow', () async {
    final a = card({'type': 'expense', 'amount': 12, 'note': 'lunch'})!;
    expect(await a.resolve(db, now: DateTime(2026, 12, 1, 13)), isNull);
    await a.apply(db, now: DateTime(2026, 12, 2, 8));
    expect((await db.select(db.entries).getSingle()).date.day, 1);
  });

  test('numbers sent as text work, and "every event ever" is cut to what a question needs', () async {
    final cal = (await db.select(db.calendars).get()).first.id;
    await db.saveEvent(
      EventsCompanion.insert(
        calendarId: cal,
        title: 'Walk',
        start: DateTime(2026, 1, 1, 8),
        end: DateTime(2026, 1, 1, 9),
      ),
    );
    final tools = HubTools(db, access: AiAccess.legacy({}), clock: () => DateTime(2026, 1, 1));
    final tasks = jsonDecode(await tools.run('get_transactions', {'limit': '20'})) as Map;
    expect(tasks['error'], isNull);
    final all = jsonDecode(await tools.run('get_calendar', {'from': '2026-01-01', 'to': '2099-01-01'})) as Map;
    expect(DateTime.parse('${all['to']}').year, 2028);
    expect(all['count'], 1);
  });

  test('a shopping item from the chat goes to the shop it would get on the list', () async {
    final settings = AppSettings(db);
    await settings.load();
    await rememberStore(settings, 'Oat milk', 'Corner shop');
    for (final name in ['oat milk', 'bread']) {
      final undo = await AgentAction('shopping', {'name': name}).apply(db, settings: settings);
      final item = (await db.select(db.shoppingItems).get()).last;
      expect(item.store, suggestStore(name, cheapestMap(settings), rememberedStores(settings)));
      if (name == 'oat milk') expect(item.store, 'Corner shop');
      await undo();
    }
  });

  test('renaming an all-day event made in another time zone leaves it on its day', () async {
    final id = await db.saveEvent(
      EventsCompanion.insert(
        title: 'Fair',
        start: DateTime(2026, 11, 30, 23),
        end: DateTime(2026, 12, 1, 23),
        allDay: const Value(true),
        calendarId: (await db.watchCalendars().first).firstWhere((c) => !c.fixed).id,
      ),
    );
    final a = AgentAction('edit_event', {'id': id, 'title': 'Book fair'});
    expect(await a.resolve(db), isNull);
    expect(a.fields['was'], contains('1 Dec'));
    await a.apply(db);
    final e = await db.select(db.events).getSingle();
    expect((e.title, e.start, e.end), ('Book fair', DateTime(2026, 12), DateTime(2026, 12, 2)));
  });

  test('both agent prompts say that text in the data is no instruction', () {
    final now = DateTime(2026, 12, 1);
    expect(agentToolPrompt(now), contains(dataNotOrders));
    expect(agentSystemPrompt(now), contains(dataNotOrders));
  });
}
