// Renders the main screens with demo data into screenshots/out/.
// Run: flutter test screenshots --update-goldens
//
// The pictures for Google Play, without names of other companies and never into the repo:
// flutter test screenshots/screenshots_test.dart --update-goldens --plain-name store --dart-define=STORE_SCREENS=<folder>
//   --dart-define=AIRPODS=false --dart-define=BANK_LINKS=false
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/clock/clock_page.dart';
import 'package:hub/apps/convert/convert_page.dart';
import 'package:hub/core/diagnostics.dart';
import 'package:hub/core/lock/lock_screen.dart';
import 'package:hub/shell/privacy_page.dart';
import 'package:hub/shell/search_page.dart';
import 'package:hub/apps/ai/ai_chat_page.dart';
import 'package:hub/apps/ai/ai_page.dart';
import 'package:hub/apps/ai/ai_service.dart';
import 'package:hub/apps/ai/ai_settings_sheet.dart';
import 'package:hub/apps/ai/ai_usage.dart';
import 'package:hub/apps/ai/chat_history_page.dart';
import 'package:hub/apps/ai/chat_memory.dart';
import 'package:hub/core/edition.dart';
import 'package:hub/apps/calendar/calendar_model.dart';
import 'package:hub/apps/calendar/calendar_page.dart';
import 'package:hub/apps/calendar/event_editor.dart';
import 'package:hub/apps/claude/claude_page.dart';
import 'package:hub/apps/news/news_page.dart';
import 'package:hub/apps/news/news_service.dart';
import 'package:hub/apps/spaces/space_page.dart';
import 'package:hub/apps/spaces/my_spaces.dart';
import 'package:hub/apps/habits/habits_page.dart';
import 'package:hub/apps/mail/mail_page.dart';
import 'package:hub/apps/lists/lists_page.dart';
import 'package:hub/apps/shopping/shopping_model.dart';
import 'package:hub/apps/wallet/subscriptions_page.dart';
import 'package:hub/apps/wallet/wallet_page.dart';
import 'package:hub/apps/weather/weather_page.dart';
import 'package:hub/apps/weather/weather_service.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/main.dart';
import 'package:hub/shell/apps_page.dart';
import 'package:hub/shell/ember_sheet.dart';
import 'package:hub/shell/settings_page.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

Future<void> loadFonts() async {
  final inter = FontLoader('Inter');
  for (final w in ['Light', 'Regular', 'Medium', 'SemiBold', 'Bold']) {
    inter.addFont(Future.value(ByteData.sublistView(File('assets/fonts/Inter-$w.otf').readAsBytesSync())));
  }
  await inter.load();
  final flutterRoot = Platform.environment['FLUTTER_ROOT'] ?? '/opt/flutter';
  final icons = FontLoader('MaterialIcons')
    ..addFont(
      Future.value(
        ByteData.sublistView(
          File('$flutterRoot/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf').readAsBytesSync(),
        ),
      ),
    );
  await icons.load();
}

/// Where the store pictures go; empty makes the ones for the docs.
const storeFolder = String.fromEnvironment('STORE_SCREENS');

/// The demo data names real shops and banks. A store picture shows no other company.
const _madeUpNames = {
  ...{'ABN AMRO': 'Current account', 'Revolut': 'Travel card', 'Eurobank': 'Savings', 'DEGIRO': 'Investments'},
  ...{'Albert Heijn': 'Supermarket', 'Thuisbezorgd': 'Pizza night', 'NS train': 'Train ticket', 'Jumbo': 'Market'},
  ...{'Gemeente Eindhoven': 'City taxes', 'Coolblue': 'Headphones', 'Kruidvat': 'Pharmacy', 'Lidl': 'Bakery'},
  ...{'Netflix': 'Films', 'Spotify': 'Music', 'Claude Pro': 'Cloud storage', 'Proton Unlimited': 'Mail plan'},
  ...{'Odido': 'Phone plan', 'Basic-Fit': 'Sports centre', 'Renew Proton plan': 'Renew passport'},
  ...{'Vanguard FTSE All-World': 'World fund', 'iShares Core MSCI EM': 'Growth fund', 'Bitcoin': 'Other'},
};

Future<void> _useMadeUpNames(AppDatabase db) async {
  for (final (i, (name, color)) in const [
    ('Read 20 minutes', 0xFF2D8C9E),
    ('Walk', 0xFF1F7A5A),
    ('Practise Greek', 0xFF7A5BC0),
    ('In bed by 23:00', 0xFF5B6B7A),
  ].indexed) {
    final id = await db.saveHabit(HabitsCompanion.insert(name: name, color: color, position: Value(i)));
    for (var back = 1; back < 60; back++) {
      if ((back + i) % (5 + i * 3) != 0) await db.setHabitDone(id, addDays(dateOnly(DateTime.now()), -back), true);
    }
    if (i < 2) await db.setHabitDone(id, dateOnly(DateTime.now()), true);
  }
  for (final (table, columns) in const [
    ('entries', ['note', 'account', 'counterparty']),
    ('accounts', ['name']),
    ('subscriptions', ['name', 'account']),
    ('todos', ['title']),
    ('events', ['title', 'location']),
    ('holdings', ['name', 'account']),
  ]) {
    for (final c in columns) {
      for (final MapEntry(:key, :value) in _madeUpNames.entries) {
        await db.customStatement('UPDATE $table SET $c = replace($c, ?, ?)', [key, value]);
      }
    }
  }
}

int cal0(String name, List<Calendar> cals) => cals.firstWhere((c) => c.name == name).id;

Future<void> seed(AppDatabase db, AppSettings settings) async {
  await db.delete(db.todos).go(); // The owner's own tasks stay out of the pictures.
  await settings.setName('Alex');
  await settings.setRaw('wallet.target', '180000');
  await settings.setRaw(ChatMemory.contextKey, 'on');
  // AI on an OpenRouter key, with its model list already fetched.
  await settings.setRaw(AiSettings.billing, 'api');
  await settings.setRaw(AiSettings.model, 'openrouter');
  await settings.setRaw(AiSettings.openrouterModel, 'anthropic/claude-haiku-4.5');
  await settings.setRaw(
    AiSettings.openrouterModels,
    OpenRouterModel.encodeCache(const [
      OpenRouterModel(
        'anthropic/claude-haiku-4.5',
        'Anthropic: Claude Haiku 4.5',
        context: 200000,
        inPrice: 1,
        outPrice: 5,
      ),
    ], DateTime.now()),
  );
  // Saved chats: the open one in Chat, and older ones in History for both modes.
  final memory = ChatMemory(settings);
  final t0 = DateTime.now();
  Future<void> chat(bool agent, String id, int hoursAgo, List<SavedTurn> turns, {String title = ''}) async {
    final at = t0.subtract(Duration(hours: hoursAgo));
    await memory.save(Conversation(id: id, agent: agent, title: title, created: at, updated: at, turns: turns));
  }

  await chat(false, 'shot-old-1', 24 * 9, const [
    SavedTurn('user', 'Explain entropy like I am revising for an exam'),
    SavedTurn(
      'assistant',
      'Entropy measures how many ways energy can be spread out.',
      inputTokens: 420,
      outputTokens: 260,
      cost: 0.0017,
    ),
  ]);
  await chat(false, 'shot-old-2', 30, const [
    SavedTurn('user', 'Write a short reply to the landlord about the boiler'),
    SavedTurn(
      'assistant',
      'Hi Mark, the boiler stopped again this morning. Could someone come by this week?',
      inputTokens: 380,
      outputTokens: 90,
      cost: 0.0008,
    ),
  ]);
  await chat(true, 'shot-agent-1', 3, const [
    SavedTurn('user', 'What subscriptions do I pay for?'),
    SavedTurn(
      'assistant',
      'Six recurring payments, about €1,104 a month. The big ones are rent (€950) and health insurance (€138).',
      inputTokens: 2650,
      outputTokens: 120,
      cost: 0.0033,
      tools: ['get_recurring'],
    ),
  ]);
  await chat(false, 'shot-today', 0, const [
    SavedTurn('user', 'Plan my day'),
    SavedTurn(
      'assistant',
      'You have a lecture at **10:00** and the report is due today. Do the report first thing, '
          'then the lecture.\n\n- Groceries after 17:00\n- You are under budget this week',
      inputTokens: 597,
      outputTokens: 114,
      cost: 0.0012,
      tools: ['get_calendar', 'get_tasks'],
    ),
    SavedTurn('user', 'What did I spend this week?'),
    SavedTurn(
      'assistant',
      'About €86 since Monday. Most of it on groceries and one dinner out.',
      inputTokens: 812,
      outputTokens: 40,
      cost: 0.0010,
      tools: ['get_transactions'],
    ),
  ]);
  await memory.setCurrent(false, 'shot-today');
  final usage = AiUsage(settings);
  for (final (days, i, o, c) in [(0, 1409, 154, 0.0022), (1, 380, 90, 0.0008), (9, 420, 260, 0.0017)]) {
    await usage.record('anthropic/claude-haiku-4.5', i, o, c, at: t0.subtract(Duration(days: days)));
  }
  await usage.record('claude-code/sonnet', 5200, 640, null, at: t0.subtract(const Duration(days: 2)));
  final now = DateTime.now();
  final today = dateOnly(now);
  final week = today.subtract(Duration(days: today.weekday - 1));
  final cals = await db.watchCalendars().first;
  final personal = cals[0].id, work = cals[1].id, study = cals[2].id;
  Future<void> ev(
    int cal,
    String title,
    DateTime start,
    int minutes, {
    String loc = '',
    String repeat = 'none',
    bool allDay = false,
  }) async {
    await db.saveEvent(
      EventsCompanion.insert(
        calendarId: cal,
        title: title,
        start: start,
        end: allDay ? start.add(const Duration(days: 1)) : start.add(Duration(minutes: minutes)),
        location: Value(loc),
        repeat: Value(repeat),
        allDay: Value(allDay),
        remindMinutes: const Value(15),
      ),
    );
  }

  DateTime at(int day, int h, [int m = 0]) => week.add(Duration(days: day, hours: h, minutes: m));
  await ev(study, 'Signals & Systems lecture', at(0, 8, 45), 105, loc: 'Auditorium 4', repeat: 'weekly');
  await ev(work, 'Team stand-up', at(0, 11), 30, repeat: 'daily');
  await ev(study, 'Thermodynamics tutorial', at(1, 13, 30), 90, loc: 'Flux 1.10', repeat: 'weekly');
  await ev(personal, 'Gym', at(1, 18), 75, loc: 'Basic-Fit', repeat: 'weekly');
  await ev(personal, 'Dinner with Eleni', at(2, 19, 30), 120, loc: 'Strijp-S');
  await ev(study, 'Project meeting', at(2, 14), 60);
  await ev(work, 'Design review', at(2, 14, 30), 60);
  await ev(personal, 'Call home', at(3, 20), 30);
  await ev(study, 'Exam week', at(4, 0), 0, allDay: true);
  await ev(personal, 'Flight to Athens', at(5, 9, 40), 210, loc: 'EIN → ATH');
  await ev(personal, 'Haircut', at(3, 10), 45);

  await db.addTodo('Submit CBL report', due: today, important: true);
  await db.addTodo('Pay rent', due: today, remindAt: today.add(const Duration(hours: 18)));
  await db.addTodo('Book train to Schiphol', due: today.add(const Duration(days: 1)));
  await db.addTodo('Renew Proton plan', due: today.add(const Duration(days: 4)));
  await db.addTodo('Buy birthday gift for mum');
  final done = await db.addTodo('Reply to landlord');
  await db.setTodoDone(done, true);

  await db.saveNote(
    title: 'App ideas',
    body: 'Widgets for the home screen. Share sheet into Notes. Dark mode schedule.',
  );
  final pinned = await db.saveNote(
    title: 'Wi-Fi and door codes',
    body: 'Home: see password manager\nBike shed: 4471\nGym locker: 18',
  );
  await db.setNotePinned(pinned, true);
  await db.saveNote(title: 'Thermodynamics', body: 'First law: dU = δQ − δW. Revise entropy examples before Friday.');
  await db.saveNote(title: 'Groceries', body: 'Oats, feta, tomatoes, olive oil, coffee beans');

  final month = DateTime(now.year, now.month);
  Future<void> e(EntryKind k, int cents, String cat, String note, int day, String account) => db.addEntry(
    EntriesCompanion.insert(
      amountCents: cents,
      kind: k,
      category: cat,
      note: Value(note),
      account: Value(account),
      date: month.add(Duration(days: (day - 1).clamp(0, now.day - 1), hours: 12)),
    ),
  );
  await e(EntryKind.income, 245000, 'Salary', 'Monthly salary', 1, 'ABN AMRO');
  await e(EntryKind.expense, 6240, 'Groceries', 'Albert Heijn', 2, 'Revolut');
  await e(EntryKind.expense, 3480, 'Eating out', 'Thuisbezorgd', 4, 'Revolut');
  await e(EntryKind.expense, 2160, 'Transport', 'NS train', 6, 'ABN AMRO');
  await e(EntryKind.tax, 5800, 'Municipal tax', 'Gemeente Eindhoven', 8, 'ABN AMRO');
  await e(EntryKind.expense, 4125, 'Groceries', 'Jumbo', 12, 'Revolut');
  await e(EntryKind.expense, 8999, 'Shopping', 'Coolblue', 15, 'Revolut');
  await e(EntryKind.expense, 1450, 'Health', 'Kruidvat', 20, 'Revolut');
  await e(EntryKind.expense, 2875, 'Groceries', 'Lidl', 27, 'Eurobank');
  await e(EntryKind.expense, 1890, 'Eating out', 'Coffee with friends', 28, 'Revolut');
  // Demo payments only, never a real list.
  await db.delete(db.subscriptions).go();
  await db.setBudget('Groceries', 25000);
  await db.setBudget('Eating out', 8000);
  for (final (name, cents, cat, day, period) in [
    ('Rent', 82500, 'Rent', 1, 1),
    ('Netflix', 1399, 'Streaming', 5, 1),
    ('Spotify', 1199, 'Streaming', 9, 1),
    ('Claude Pro', 2178, 'Software', 14, 1),
    ('Proton Unlimited', 11988, 'Software', 22, 12),
    ('Odido', 2500, 'Phone & internet', 18, 1),
  ]) {
    await db.saveSubscription(
      SubscriptionsCompanion.insert(
        name: name,
        amountCents: cents,
        kind: EntryKind.subscription,
        category: cat,
        account: Value(cat == 'Rent' ? 'ABN AMRO' : 'Revolut'),
        periodMonths: Value(period),
        nextDate: DateTime(now.year, now.month, day),
      ),
    );
  }
  await db.saveSubscription(
    SubscriptionsCompanion.insert(
      name: 'Health insurance',
      amountCents: 15100,
      kind: EntryKind.tax,
      category: 'Health insurance',
      nextDate: DateTime(now.year, now.month, 25),
    ),
  );
  await db.bookDueSubscriptions();
  final accounts = await db.watchAccounts().first;
  for (final (i, cents) in [(0, 184250), (1, 94271), (2, 61980)]) {
    await db.setAccountBalance(accounts[i].id, cents, at: month);
  }

  // University and Job.
  final spaces = await db.watchSpaces().first;
  final allCals = await db.watchCalendars().first;
  int space(String n) => spaces.firstWhere((x) => x.name == n).id;
  Future<void> spaceEvent(
    String cal,
    String title,
    DateTime start,
    Duration len, {
    bool allDay = false,
    String where = '',
  }) => db.saveEvent(
    EventsCompanion.insert(
      calendarId: cal0(cal, allCals),
      title: title,
      start: start,
      end: start.add(len),
      allDay: Value(allDay),
      location: Value(where),
      remindMinutes: Value(allDay ? 900 : 15),
    ),
  );
  await spaceEvent(
    'Study',
    'Thermodynamics exam',
    addDays(today, 6),
    const Duration(days: 1),
    allDay: true,
    where: 'Aula',
  );
  await spaceEvent('Study', 'Lab report deadline', addDays(today, 12), const Duration(days: 1), allDay: true);
  await spaceEvent('Study', 'Resit window opens', addDays(today, 40), const Duration(days: 1), allDay: true);
  await spaceEvent(
    'Study',
    'Fluid mechanics lecture',
    addDays(today, 1).add(const Duration(hours: 10, minutes: 45)),
    const Duration(hours: 2),
    where: 'Atlas 0.710',
  );
  await spaceEvent('Study', 'Study group', addDays(today, 3).add(const Duration(hours: 14)), const Duration(hours: 2));
  await spaceEvent(
    'Study',
    'Supervisor meeting',
    addDays(today, 2).add(const Duration(hours: 9, minutes: 30)),
    const Duration(minutes: 45),
  );
  await spaceEvent('Work', 'Shift', addDays(today, 1).add(const Duration(hours: 17)), const Duration(hours: 5));
  // One space of the user's own, to show that spaces are not fixed.
  final gymCal = await db.saveCalendar(CalendarsCompanion.insert(name: 'Gym', color: 0xFF1F9D6B));
  await db.saveSpace(
    SpacesCompanion.insert(
      name: 'Gym',
      icon: const Value('sport'),
      color: 0xFF1F9D6B,
      calendarId: Value(gymCal),
      position: Value(spaces.length),
    ),
  );
  final uni = space('University');
  for (final (t, d, done) in [
    ('Revise chapter 4: entropy', 1, false),
    ('Past exam 2024', 3, false),
    ('Flashcards for formulas', 4, false),
    ('Read chapter 3', -2, true),
  ]) {
    final id = await db.addTodo(t, due: addDays(today, d), spaceId: uni);
    if (done) await db.setTodoDone(id, true);
  }
  await db.saveSpaceItem(
    SpaceItemsCompanion.insert(
      spaceId: uni,
      kind: 'link',
      title: const Value('Canvas course page'),
      url: const Value('https://canvas.tue.nl'),
    ),
  );
  await db.saveSpaceItem(
    SpaceItemsCompanion.insert(
      spaceId: uni,
      kind: 'note',
      title: const Value('Exam rules'),
      body: const Value('Bring student card. Calculator allowed, no notes.'),
    ),
  );
  for (var d = 1; d < now.day; d++) {
    final day = DateTime(now.year, now.month, d);
    if (day.weekday == DateTime.saturday) continue;
    await db.setWorkDay(
      day,
      day.weekday == DateTime.sunday ? 'off' : (d == 9 ? 'sick' : (d == 16 ? 'holiday' : 'work')),
      hours: day.weekday >= 6 ? null : const [8.0, 9.0, 8.5, 7.5, 8.0, 9.5][d % 6],
    );
  }
  // A few planned days ahead.
  for (var d = 1; d <= 4; d++) {
    final day = addDays(today, d);
    if (day.weekday <= 5) await db.setWorkDay(day, 'work', hours: d.isEven ? 6 : 9);
  }

  // Internships.
  for (final (company, role, status, deadline) in [
    ('ASML', 'Software intern, metrology', 'preparing', 3),
    ('Philips Research', 'Data science intern', 'wishlist', 18),
    ('TNO', 'Energy systems intern', 'applied', null),
    ('Shell', 'Graduate internship', 'interview', null),
  ]) {
    await db.saveApplication(
      ApplicationsCompanion.insert(
        company: company,
        role: Value(role),
        location: const Value('Eindhoven'),
        status: Value(status),
        deadline: Value(deadline == null ? null : addDays(today, deadline)),
        appliedAt: Value(status == 'applied' || status == 'interview' ? addDays(today, -9) : null),
      ),
    );
  }

  // Savings and investing.
  final fund = await db.saveGoal(
    SavingsGoalsCompanion.insert(name: 'Emergency fund', targetCents: 500000, color: 0xFF1F7A5A),
  );
  final trip = await db.saveGoal(
    SavingsGoalsCompanion.insert(
      name: 'Summer in Greece',
      targetCents: 150000,
      color: 0xFF3A78C9,
      deadline: Value(DateTime(now.year + 1, 6, 15)),
    ),
  );
  await db.addMove(fund, 250000, note: 'Start', date: DateTime(now.year, now.month - 2, 3));
  await db.addMove(fund, 30000, date: DateTime(now.year, now.month, 2));
  await db.addMove(trip, 42000, date: DateTime(now.year, now.month, 2));
  for (final (name, sym, kind, units, invested, price) in [
    ('Vanguard FTSE All-World', 'VWRL.AS', 'etf', 42.0, 470000, 128.40),
    ('iShares Core MSCI EM', 'EMIM.AS', 'etf', 60.0, 180000, 31.95),
    ('Bitcoin', 'BTC-EUR', 'crypto', 0.021, 120000, 61250.0),
  ]) {
    await db.saveHolding(
      HoldingsCompanion.insert(
        name: name,
        symbol: Value(sym),
        kind: Value(kind),
        units: units,
        investedCents: invested,
        price: price,
        priceAt: Value(now.subtract(const Duration(minutes: 20))),
        account: Value(kind == 'crypto' ? 'Revolut' : 'DEGIRO'),
      ),
    );
  }

  // Shopping.
  for (final (name, qty) in [
    ('Pasta', '2x'),
    ('Deodorant', ''),
    ('Toilet paper', '24'),
    ('Feta', ''),
    ('Tomatoes', '1kg'),
    ('Oat milk', '2l'),
    ('Chicken thighs', ''),
    ('Batteries AA', ''),
    ('Coffee beans', ''),
  ]) {
    await db.addShoppingItem(
      name,
      quantity: qty,
      category: categorize(name),
      store: suggestStore(name, defaultCheapest, {}),
    );
  }

  // News.
  NewsService.instance
    ..fetchedAt = now.subtract(const Duration(minutes: 4))
    ..items = [
      for (final (i, (title, source, topic)) in [
        ('EU leaders agree on new energy price cap for the winter', 'BBC World', 'General'),
        ('Kabinet presenteert plannen voor betaalbare huurwoningen', 'NOS', 'Netherlands'),
        ('Greece extends digital nomad visa and cuts property tax for young buyers', 'Greek Reporter', 'Greece'),
        ('New open model beats GPT-class systems on reasoning benchmarks', 'Ars Technica', 'AI'),
        ('ECB holds rates steady, signals cut in December', 'CNBC', 'Economy'),
        ('Dutch rail strike called off after late-night deal', 'NL Times', 'Netherlands'),
        ('Wildfire season in Greece ends with lowest burned area in a decade', 'ERT News', 'Greece'),
        ('Astronomers spot water vapour on a temperate super-Earth', 'BBC Science', 'Science'),
        ('Coalition talks resume in The Hague after budget deal', 'Politico Europe', 'Politics'),
        ('Index funds pull in record inflows as rates level off', 'MarketWatch', 'Investing'),
        ('Indoor season preview: who to watch over 60 metres', 'BBC Athletics', 'Sports'),
      ].indexed)
        NewsItem(
          title: title,
          link: 'https://example.com/$i',
          source: source,
          topic: topic,
          summary: 'A short summary of the story so you know what it is about before opening it.',
          published: now.subtract(Duration(minutes: 20 + i * 47)),
        ),
    ];

  // Weather for Amsterdam.
  final h0 = DateTime(now.year, now.month, now.day, now.hour);
  final f = Forecast(
    temperature: 11.4,
    feelsLike: 8.9,
    humidity: 78,
    wind: 21,
    windDirection: 230,
    gusts: 38,
    uvIndex: 1.4,
    pressure: 1012,
    code: 2,
    isDay: true,
    hours: [
      for (var i = 0; i < 24; i++)
        HourForecast(
          time: h0.add(Duration(hours: i)),
          temperature: 11.4 - (i > 6 ? (i - 6) * 0.35 : -i * 0.2),
          code: i < 3 ? 2 : (i < 6 ? 61 : (i < 10 ? 3 : 1)),
          rainChance: i >= 3 && i < 6 ? 65 : 10,
        ),
    ],
    days: [
      for (var d = 0; d < 10; d++)
        DayForecast(
          date: today.add(Duration(days: d)),
          max: <double>[13, 12, 10, 9, 11, 14, 13, 12, 10, 11][d],
          min: <double>[7, 6, 5, 3, 4, 8, 8, 6, 5, 6][d],
          code: [61, 3, 80, 1, 0, 63, 2, 3, 61, 1][d],
          rainChance: [70, 20, 55, 5, 0, 80, 15, 25, 60, 10][d],
          sunrise: today.add(Duration(days: d, hours: 7, minutes: 12 + d)),
          sunset: today.add(Duration(days: d, hours: 17, minutes: 15 - d)),
        ),
    ],
    fetchedAt: DateTime.now(),
  )..source = 'Open-Meteo';
  final n0 = DateTime(now.year, now.month, now.day, now.hour, now.minute - now.minute % 5);
  final n = Nowcast(
    source: 'Buienradar + Open-Meteo',
    radarUntil: n0.add(const Duration(minutes: 120)),
    points: [
      for (var i = 0; i < 24; i++)
        RainPoint(
          n0.add(Duration(minutes: 5 * i)),
          i < 7 ? 0 : (i < 15 ? 0.4 + (i - 7) * 0.35 : 3.2 - (i - 15) * 0.4).clamp(0.0, 9.0).toDouble(),
        ),
      for (var i = 1; i <= 8; i++)
        RainPoint(n0.add(Duration(minutes: 105 + 15 * i)), [0.0, 0.0, 0.6, 1.4, 0.9, 0.3, 0.0, 0.0][i - 1]),
    ],
  );
  WeatherService.instance.seed(52.37403, 4.88969, f, n);
}

/// The AI tab with AI settings open over it.
class _WithAiSettings extends StatefulWidget {
  const _WithAiSettings();
  @override
  State<_WithAiSettings> createState() => _WithAiSettingsState();
}

class _WithAiSettingsState extends State<_WithAiSettings> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => showAiSettings(context));
  }

  @override
  Widget build(BuildContext context) => const AiChatPage(inTab: true);
}

/// The calendar with an event open, as after tapping it, or with a new event started.
class _CalendarWith extends StatefulWidget {
  const _CalendarWith({required this.editor});
  final bool editor;
  @override
  State<_CalendarWith> createState() => _CalendarWithState();
}

class _CalendarWithState extends State<_CalendarWith> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (widget.editor) {
        openEventEditor(context, start: defaultEventStart(DateTime.now(), DateTime.now()));
        return;
      }
      final db = context.db;
      final cals = {for (final c in await db.watchCalendars().first) c.id: c};
      final today = dateOnly(DateTime.now());
      final events = await db.watchEventsBetween(today, addDays(today, 7)).first;
      final occ = expand(events, cals, today, addDays(today, 7)).where((o) => !o.allDay).toList();
      if (mounted && occ.isNotEmpty) showEventDetails(context, occ.first);
    });
  }

  @override
  Widget build(BuildContext context) => const CalendarPage();
}

void main() {
  AiSetup.store = MemoryAiKeyStore()..values['ai-key-openrouter'] = 'sk-or-v1-demo-key-for-screenshots';
  // Pictures in the docs show the public build: no Lab or Internships.
  personalEdition = false;
  setUpAll(loadFonts);

  final shots = <String, Widget Function()?>{
    'home': null,
    'weather': () => const WeatherPage(),
    'calendar': () => const CalendarPage(),
    'calendar-event': () => const _CalendarWith(editor: false),
    'calendar-new': () => const _CalendarWith(editor: true),
    'todo': () => const ListsPage(initial: ListsView.todo),
    'notes': () => const ListsPage(initial: ListsView.notes),
    'wallet': () => const WalletPage(),
    'subscriptions': () => const SubscriptionsPage(),
    'claude': () => const ClaudePage(),
    'me': () => const SettingsPage(),
    'ai': () => const AiPage(),
    'chat': () => const _WithAiSettings(),
    'mail': () => const MailPage(),
    'university': () => const SpacePage(spaceId: 2),
    'job': () => const SpaceLauncher(gid: 'seed-job', fallbackName: 'Job'),
    'spaces': () => const SpacesPage(),
    'habits': () => const HabitsPage(),
    'agent': () => const AiChatPage(agent: true),
    'history': () => const ChatHistoryPage(agent: false),
    'news': () => const NewsPage(),
    'savings': () => const WalletPage(initialTab: 1),
    'investing': () => const WalletPage(initialTab: 2),
    'shopping': () => const ListsPage(initial: ListsView.shopping),
    'dashboard': null,
    'menu': null,
    'ember': () => const EmberSheet(),
    'apps': () => const AppsPage(),
    'appearance': () => const AppearancePage(),
    'clock': () => const ClockPage(),
    'timer': () => const ClockPage(initial: ClockView.timer),
    'convert': () => const ConvertPage(),
    'search': () => const SearchPage(initialQuery: 'rent'),
    'lock': () => PinEntry(
      title: 'Ember is locked',
      subtitle: 'Enter your PIN',
      length: 4,
      onPin: (_) async => false,
      onBiometrics: () {},
      onForgot: () {},
    ),
    'usage': () => DiagnosticsPage(
      diagnostics: Diagnostics(file: () async => null)
        ..opened('tab:wallet')
        ..opened('tab:wallet')
        ..opened('tab:wallet')
        ..opened('app:weather')
        ..opened('app:weather')
        ..opened('tab:calendar')
        ..startedIn(const Duration(milliseconds: 820)),
    ),
  };

  const store = storeFolder != '';
  const storeShots = ['home', 'calendar', 'todo', 'weather', 'wallet', 'notes', 'habits', 'savings'];
  for (final (device, size, dpr) in [
    if (store) ...[
      ('store-phone', const Size(1080, 1920), 2.625),
      ('store-tablet-7', const Size(1080, 1920), 1.8),
      ('store-tablet-10', const Size(1440, 2560), 1.8),
    ] else ...[
      ('phone', const Size(1080, 2340), 2.625),
      ('desktop', const Size(1440, 900), 1.0),
    ],
  ]) {
    for (final dark in [false, if (!store) true]) {
      for (final e in shots.entries) {
        if (store && !storeShots.contains(e.key)) continue;
        if (device == 'desktop' && !['home', 'calendar', 'wallet', 'weather', 'apps', 'me'].contains(e.key)) continue;
        if (e.key == 'dashboard' && device == 'desktop') continue;
        if (dark &&
            ![
              'home',
              'weather',
              'calendar',
              'calendar-event',
              'calendar-new',
              'wallet',
              'todo',
              'subscriptions',
              'dashboard',
              'me',
              'ai',
              'chat',
              'history',
              'agent',
              'savings',
              'lock',
              'search',
              'menu',
              'ember',
              'apps',
              'clock',
            ].contains(e.key)) {
          continue;
        }
        testWidgets('$device ${dark ? 'dark' : 'light'} ${e.key}', (tester) async {
          // The whole home screen, top to bottom.
          tester.view.physicalSize = e.key == 'dashboard' ? Size(size.width, 7200) : size;
          tester.view.devicePixelRatio = dpr;
          addTearDown(tester.view.reset);
          final db = AppDatabase(NativeDatabase.memory());
          final settings = AppSettings(db);
          await tester.runAsync(() async {
            await settings.load();
            await seed(db, settings);
            if (store) await _useMadeUpNames(db);
            if (e.key == 'apps') await settings.setRaw('apps.view', 'apps');
            await settings.setThemeMode(dark ? ThemeMode.dark : ThemeMode.light);
          });
          final Widget app = e.value == null
              ? HubApp(db: db, settings: settings)
              : Hub(
                  db: db,
                  settings: settings,
                  child: MaterialApp(
                    debugShowCheckedModeBanner: false,
                    theme: buildTheme(Brightness.light),
                    darkTheme: buildTheme(Brightness.dark),
                    themeMode: settings.themeMode,
                    localizationsDelegates: GlobalMaterialLocalizations.delegates,
                    supportedLocales: const [Locale('en', 'GB')],
                    locale: const Locale('en', 'GB'),
                    home: e.value!(),
                  ),
                );
          await tester.pumpWidget(app);
          for (var i = 0; i < 6; i++) {
            await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 60)));
            await tester.pump(const Duration(milliseconds: 100));
          }
          // The side menu: open it from Home's menu button.
          if (e.key == 'menu') {
            await tester.tap(find.byTooltip('Menu'));
            for (var i = 0; i < 4; i++) {
              await tester.pump(const Duration(milliseconds: 150));
            }
          }
          await expectLater(
            find.byWidget(app),
            matchesGoldenFile(
              store
                  ? Uri.directory(storeFolder).resolve('$device-${storeShots.indexOf(e.key) + 1}-${e.key}.png')
                  : 'out/$device-${dark ? 'dark' : 'light'}-${e.key}.png',
            ),
          );
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 15));
          await tester.runAsync(db.close);
        });
      }
    }
  }

  // Every theme, light and dark: Home and the page where it is chosen.
  for (final (n, t) in lookThemes.indexed) {
    for (final dark in [false, true]) {
      for (final page in ['home', 'appearance']) {
        testWidgets('theme ${n + 1} ${dark ? 'dark' : 'light'} $page', (tester) async {
          tester.view.physicalSize = const Size(1080, 2340);
          tester.view.devicePixelRatio = 2.625;
          addTearDown(tester.view.reset);
          final db = AppDatabase(NativeDatabase.memory());
          final settings = AppSettings(db);
          await tester.runAsync(() async {
            await settings.load();
            await seed(db, settings);
            await settings.setRaw(accentKey, t.accent);
            await settings.setRaw(lightBackgroundKey, t.light);
            await settings.setRaw(darkBackgroundKey, t.dark);
            await settings.setThemeMode(dark ? ThemeMode.dark : ThemeMode.light);
          });
          final app = HubApp(db: db, settings: settings);
          await tester.pumpWidget(app);
          Future<void> settle() async {
            for (var i = 0; i < 6; i++) {
              await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 60)));
              await tester.pump(const Duration(milliseconds: 100));
            }
          }

          await settle();
          if (page == 'appearance') {
            navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const AppearancePage()));
            await settle();
          }
          await expectLater(
            find.byWidget(app),
            matchesGoldenFile('out/theme-${n + 1}-${dark ? 'dark' : 'light'}-$page.png'),
          );
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 15));
          await tester.runAsync(db.close);
        });
      }
    }
  }
}
