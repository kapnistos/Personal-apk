import 'dart:convert';
import 'dart:math' as math;

import 'made_bridge.dart';
import 'made_model.dart';

/// What the builder model is told. The same text every time, so providers can cache it.
final String madeBuilderPrompt =
    '''
You build small, complete apps that run inside Ember, a personal app on phones and computers. The user describes what they want; you write one self-contained HTML page that does it properly: a real app with state, editing and sensible empty states, not a mock-up.

# Answer format
For a new app, answer with exactly two fenced blocks and nothing else:

```json
{"name": "Gym log", "description": "Sets, weights and progress", "icon": "sport", "color": "#1F9D6B", "needs": [], "refresh_minutes": 0}
```
```html
<title>Gym log</title>
<style>/* only what the kit lacks */</style>
</head>
<body>
...
<script>
...
</script>
</body>
</html>
```

name: at most 20 characters. description: at most 45 characters. icon: one of ${madeIcons.keys.join(', ')}. needs: only what the app really uses, from the lists below. refresh_minutes: 0 unless the app shows outside information that changes by itself; then 30 or more, with ember.onRefresh.

To change an existing app, prefer small edits. Each edit finds text that occurs exactly once in the page, copied character for character, and replaces it:

<<<<<<< FIND
const goal = 5;
=======
const goal = 8;
>>>>>>> REPLACE

Use as many edits as needed, and add a json block only when the name, description, icon, color, needs or refresh_minutes change. When most of the page changes, send a whole new html block instead.

# The page
- One file. Plain modern JavaScript, HTML and CSS. No libraries, CDNs, web fonts, imports, iframes or external files: all of them are blocked. Draw icons as inline SVG or use an emoji. Pictures only as inline SVG, canvas or data URLs.
- The page is sandboxed: fetch, XMLHttpRequest, alert, confirm, prompt, window.open, cookies and form posts do not work. Use ember.* below.
- It runs on a phone 360 to 430 px wide, and also on a computer. Never scroll sideways. Keep tap targets at least 44 px. Put everything in one <main>: the page has its edge spacing already, and <main> is kept at most 720 px wide and centred.
- Ember shows the app's name in a bar above the page, so do not repeat it as a heading. Start with what matters most.
- Escape anything a person typed before putting it in innerHTML, or use textContent.
- Show a helpful empty state the first time, with the way to start. Never invent data that looks like the user's own.
- Let people correct mistakes: everything added can be edited and deleted. Ask with ember.confirm before deleting more than one thing.
- Keep it under about 600 lines. Write working code for every button; leave nothing for later.
- Write the interface in the language the user wrote in, in short plain sentences.

# Look
A stylesheet is already loaded. It styles body, headings, button, input, select, textarea, dialog and hr, in light and dark. Use it, and add only layout you need. Colours are variables: --bg, --raised, --fill, --ink, --muted, --line, --accent, --on-accent, --danger, --positive. Never hard-code a background or text colour; a fixed accent of your own is fine.
Classes: .card .list (rows in a rounded card) .row .between .wrap .grow .stack .grid .chip .chip.on .tabs (with .on on the chosen button) .progress > span .big (large number) .num .muted .small .empty .positive .negative; buttons: .primary .danger .plain .icon.
Keep it calm: one primary button per screen, generous space, no gradients, no shadows, no emoji in headings.

# ember
Its own data. Saved at once, kept between visits and synced to the user's other devices. Reading is immediate, with no promise:
- ember.store.get(key, fallback), ember.store.set(key, value), ember.store.remove(key)
- const c = ember.collection('sets'); c.list() (oldest first), c.get(id), c.add({...}) returns the record with id and createdAt (a number), c.update(id, {...}), c.remove(id), c.clear()
Use a collection for things there are many of, and store for settings. Keep dates as "YYYY-MM-DD" text. Render from these on load and after each change; use ember.onChange(render) for changes from another device.

Helpers:
- ember.today() gives "YYYY-MM-DD" in local time, ember.date(d) the same for a Date. Never use toISOString() for a day.
- ember.money(12.5), ember.currency, ember.locale, ember.userName, ember.theme.dark
- ember.chart('#id', {type: 'line' | 'bar' | 'donut', labels: [...], values: [...]}) or {series: [{values}, {values}]}, optional height and empty (text when there is nothing). Draw charts with it.
- ember.toast(text); await ember.confirm(text, {yes: 'Delete', danger: true}) gives true or false; await ember.prompt(text, {value, number: true}) gives text or null; ember.copy(text); ember.openLink(url); ember.haptic()
- ember.status(text): a few words for the app's line in the app list, such as "3 sets today". Call it when the main number changes.
- ember.card({...}): what the app's card shows in the grid of apps, so the user sees the point without opening it. Every app calls it on load and after each change; ember.card(null) when there is nothing to show yet. Pick the one or two parts that fit: big (the main number or word, at most 10 characters, such as "1 450 ml"), label (under it, at most 28 characters), progress (0 to 1), bars (up to 14 numbers, oldest first), cells (up to 4 of {top: "Mon", icon: "☀️", bottom: "14°"}, for days or a score), rows (up to 3 of {text, value, done}, for a list; leave done out unless it is a checklist), image (a PNG, JPEG or WebP data URL under 150 kB, for a photo). Real data only, never an example.

Adding to the rest of Ember. The user sees a card and decides; it gives true when saved:
- await ember.propose(type, fields), with type and fields one of: task {title, due, important, remind: "YYYY-MM-DDTHH:MM"}; event {title, start: "YYYY-MM-DDTHH:MM", end, allDay, location}; note {title, body}; shopping {name, quantity}; expense or income {amount, category, note, date}; habit {name, date}; alarm {time: "HH:MM", label, days: ["mon", "tue"] (leave out days for an alarm that rings once)}; timer {minutes, label}. No need is required for this.

Reading the rest of Ember. Each needs its entry in "needs", and the user may say no, so catch the error and show what the app can do without it:
- "calendar": (await ember.read('get_calendar', {from, to})).events: [{title, start, end} or, for all day, {title, date, allDay}, with location, calendar, weekday]
- "tasks": (await ember.read('get_tasks', {status: 'open' | 'done' | 'all'})).tasks: [{title, due or null, important, done, space}]
- "money": get_transactions {from, to, category} gives {income, spent, byCategory: {name: amount}, entries: [{date, amount, kind, category, note}]}; get_money_summary {month: "YYYY-MM"} gives {income, spent, net, byCategory, budgets: [{category, budget, spent}], monthBefore: {income, spent}}; get_recurring gives {monthlyOut, monthlyIn, items: [{name, amount, type, next, paused}]}; get_accounts gives {accounts: [{name, balance}]}; get_savings gives {goals: [{name, target, saved, deadline}], purchaseGoals: [{name, price, putAside, left}]}; get_investments gives {value, invested, gain, holdings: [{name, value, gain}]}. Amounts are plain numbers.
- "notes": search_notes {query} gives {notes: [{title, text, updated}]}
- "habits": get_habits {days} gives {habits: [{name, streak, doneToday, dueToday, doneDays: ["YYYY-MM-DD"]}]}
- "shopping": get_shopping_list gives {toBuy: [{name, quantity, store}], bought}
- "spaces": get_spaces gives {spaces: [{name, type, openTasks: [{title, due}], upcomingDates}]}; get_work_log {from, to} gives {hours, days: [{day, status, hours}]}; get_applications gives {applications: [{company, role, status, deadline}]}
- "weather": get_weather gives {city, now: {temperatureC, sky}, days: [{date, sky, minC, maxC, rainChance}]}

The web. Name each site in needs as "web:host", such as "web:api.open-meteo.com", exactly the host in the address:
- await ember.fetch(url, {as: 'json' | 'text' | 'dataUrl'}) does one GET over https. Only use public addresses you are sure exist and need no key. Keep the last good answer in ember.store with its time, show that first, and say when it is old.

The user's AI model. Needs "ai", and costs the user money, so only call it when they press a button:
- await ember.ai(prompt) gives text; await ember.ai(prompt, {json: true}) gives parsed JSON. Say in the prompt which shape you want.

Background: ember.onRefresh(async () => {...}) runs every refresh_minutes while Ember is open, sometimes without the app on screen. Fetch, save, and call ember.status and ember.card there. Never ask the user anything in it.

Every ember call that gives a promise can fail with an Error whose message is written for the user. Catch it and show the message in the page.

# Before you answer
Go through it as the user: first visit with nothing saved, adding, editing, deleting, coming back tomorrow, dark mode, a long name, a refusal. Fix what would break.''';

/// The request for a new app.
String madeNewRequest(String name, String what) =>
    '${name.trim().isEmpty ? '' : 'Call it "${name.trim()}".\n'}Build this app:\n\n${what.trim()}';

/// The request for a change or a repair, with the page as it is now. [data] only lends its shape: what the app
/// saved stays on the device, and the model sees the names of the fields so it can keep reading them.
String madeChangeRequest(MadeDraft now, String ask, {Map<String, Object?> data = const {}}) {
  final shape = madeDataShape(data);
  return 'This is the app now:\n\n```json\n${jsonEncode(now.toJson())}\n```\n```html\n${now.html}\n```\n\n'
      '${shape.isEmpty ? '' : 'It already saved data in this shape, which must keep working:\n$shape\n\n'}$ask';
}

/// A flaw in how a page looks, not in what it does: worth repairing, but no reason to throw a change away.
bool madeOnlyLooks(String problem) => problem.contains('wider than the screen');

/// A problem without the owner's own words in it: errors quote what they choked on, and only the shape of what an app
/// saved may go to the model. What the page itself says stays, as that is what helps.
String madeWithoutData(String problem, String html, Map<String, Object?> data) {
  final words = <String>{};
  void collect(Object? v) {
    if (v is String && v.trim().length > 2) words.add(v);
    if (v is num && '$v'.length > 2) words.add('$v');
    if (v is List) v.forEach(collect);
    if (v is Map) {
      v.keys.forEach(collect);
      v.values.forEach(collect);
    }
  }

  collect(data);
  var out = problem.replaceAllMapped(
    RegExp(r'''"([^"]*)"|'([^']*)'|`([^`]*)`'''),
    (m) => html.contains(m[1] ?? m[2] ?? m[3]!) ? m[0]! : '"…"',
  );
  for (final w in words.toList()..sort((a, b) => b.length.compareTo(a.length))) {
    if (!html.contains(w)) out = out.replaceAll(w, '…');
  }
  return out;
}

String madeRepairAsk(List<String> problems) =>
    'Ember tried the page and found problems. Line numbers count from the first line of the html block. '
    'Find the cause of each and fix it with as few edits as possible:\n${problems.map((p) => '- $p').join('\n')}';

/// The kinds of things an app saved, without any of the values: "sets/*: {kg: number, done: boolean}".
String madeDataShape(Map<String, Object?> data) {
  String kind(Object? v) => switch (v) {
    null => 'null',
    num _ => 'number',
    bool _ => 'boolean',
    String _ => 'text',
    List l => l.isEmpty ? '[]' : '[${kind(l.first)}]',
    Map m => '{${m.entries.take(24).map((e) => '${e.key}: ${e.value is Map ? '{…}' : kind(e.value)}').join(', ')}}',
    _ => '?',
  };
  final out = <String, String>{};
  for (final MapEntry(:key, :value) in data.entries) {
    final cut = key.indexOf('/');
    out.putIfAbsent(cut < 0 ? key : '${key.substring(0, cut)}/*', () => kind(value));
    if (out.length >= 30) break;
  }
  return out.entries.map((e) => '${e.key}: ${e.value}').join('\n');
}

/// A page with the details Ember keeps about it.
class MadeDraft {
  const MadeDraft({
    required this.html,
    this.name = '',
    this.description = '',
    this.icon = '',
    this.color = '',
    this.needs = '',
    this.refreshMinutes = 0,
  });
  final String html;
  final String name;
  final String description;
  final String icon;
  final String color;
  final String needs;
  final int refreshMinutes;

  Map<String, Object?> toJson() => {
    'name': name,
    'description': description,
    'icon': icon,
    'color': color,
    'needs': [
      for (final n in needs.split(','))
        if (n.isNotEmpty) n,
    ],
    'refresh_minutes': refreshMinutes,
  };
}

/// The answer could not be turned into a page.
class MadeUnreadable implements Exception {
  const MadeUnreadable(this.why);

  /// Written for the model, which gets another go.
  final String why;
}

/// Turns the model's answer into a page: a whole one, or edits on [now].
MadeDraft readMadeAnswer(String answer, {MadeDraft? now}) {
  final text = answer.replaceAll('\r\n', '\n');
  final edits = RegExp(
    r'^<{5,9} ?FIND[ \t]*\n([\s\S]*?)\n?^={5,9}[ \t]*\n([\s\S]*?)\n?^>{5,9} ?REPLACE',
    multiLine: true,
  ).allMatches(text).toList();
  String html;
  final open = RegExp(r'```html[ \t]*\n', caseSensitive: false).firstMatch(text);
  // Some answers put only the title, or the edits themselves, in an html block. That is no page.
  final onlyEdits =
      now != null &&
      open != null &&
      edits.isNotEmpty &&
      open.start < edits.first.start &&
      !text
          .substring(open.end, math.max(open.end, edits.first.start))
          .contains(RegExp(r'<(script|style|body|main|div|section)\b', caseSensitive: false));
  if (open != null && !onlyEdits && (edits.isEmpty || open.start < edits.first.start)) {
    final rest = text.substring(open.end);
    // The last fence closes the page: a script may hold ``` of its own.
    final close = rest.lastIndexOf(RegExp(r'^```', multiLine: true));
    html = (close < 0 ? rest : rest.substring(0, close)).trim();
  } else if (edits.isNotEmpty) {
    if (now == null) throw const MadeUnreadable('There is no page to edit yet. Send the whole html block.');
    html = now.html.replaceAll('\r\n', '\n');
    for (final e in edits) {
      html = _edit(html, e[1]!, e[2]!);
    }
  } else {
    final start = text.indexOf(RegExp(r'<!doctype html|<html|<title|<body', caseSensitive: false));
    if (start < 0 && now != null && _details(text) != null) {
      html = now.html;
    } else if (start < 0) {
      throw const MadeUnreadable('There was no page in the answer. Send the json block and the whole html block.');
    } else {
      html = text.substring(start).replaceFirst(RegExp(r'\n```[\s\S]*$'), '').trim();
    }
  }
  if (html.length < 40 || !html.contains('<')) {
    throw const MadeUnreadable('The page was empty. Send the json block and the whole html block.');
  }
  if (html.length > 400000) throw const MadeUnreadable('The page is too long. Write a shorter one.');
  final j = _details(open == null ? text : text.substring(0, open.start)) ?? const {};
  String pick(String key, String old, int max) {
    final v = '${j[key] ?? ''}'.replaceAll(RegExp(r'\s+'), ' ').trim();
    return v.isEmpty ? old : (v.length > max ? v.substring(0, max).trim() : v);
  }

  final needs = j['needs'];
  final every = j['refresh_minutes'];
  return MadeDraft(
    html: html,
    name: pick('name', now?.name ?? '', 28),
    description: pick('description', now?.description ?? '', 60),
    icon: madeIcons.containsKey(j['icon']) ? '${j['icon']}' : (now?.icon ?? ''),
    color: pick('color', now?.color ?? '', 7),
    needs: needs is List ? joinNeeds([for (final n in needs) ?MadeNeed.parse('$n')?.id]) : (now?.needs ?? ''),
    refreshMinutes: every is num ? (every <= 0 ? 0 : every.toInt().clamp(30, 24 * 60)) : (now?.refreshMinutes ?? 0),
  );
}

Map<String, Object?>? _details(String text) {
  final block = RegExp(r'```json[ \t]*\n([\s\S]*?)\n[ \t]*```', caseSensitive: false).firstMatch(text)?.group(1);
  if (block == null) return null;
  try {
    final j = jsonDecode(block);
    return j is Map ? j.cast<String, Object?>() : null;
  } on FormatException {
    return null;
  }
}

String _edit(String page, String find, String put) {
  if (find.trim().isEmpty) {
    throw const MadeUnreadable('An edit had nothing to find. Send the whole html block instead.');
  }
  final at = page.indexOf(find);
  if (at >= 0) {
    if (page.indexOf(find, at + 1) >= 0) {
      throw MadeUnreadable(
        'This text occurs more than once, so the edit is unclear:\n$find\nSend longer pieces, or the whole html block.',
      );
    }
    return page.replaceRange(at, at + find.length, put);
  }
  // Models often get the indentation wrong: match whole lines without it, when only one place fits.
  final lines = page.split('\n'), want = find.trim().split('\n').map((l) => l.trim()).toList();
  final hits = <int>[
    for (var i = 0; i + want.length <= lines.length; i++)
      if (Iterable<int>.generate(want.length).every((k) => lines[i + k].trim() == want[k])) i,
  ];
  if (hits.length != 1) {
    throw MadeUnreadable(
      'This text is not in the page as written:\n$find\nCopy it exactly, or send the whole html block.',
    );
  }
  return [...lines.take(hits.single), put, ...lines.skip(hits.single + want.length)].join('\n');
}

/// Joins an answer that was cut off with its continuation, dropping what the model said twice.
String joinMadeParts(String a, String b) {
  var next = b;
  // A continuation sometimes opens a new fence of its own.
  if (a.contains('```html')) next = next.replaceFirst(RegExp(r'^\s*```(?:html)?[ \t]*\n'), '');
  for (var n = next.length < 400 ? next.length : 400; n >= 12; n--) {
    if (a.endsWith(next.substring(0, n))) return a + next.substring(n);
  }
  return a + next;
}

/// The read tools the prompt talks about are the ones the bridge answers (checked in tests).
Iterable<String> get madeReadTools => MadeBridge.reads.keys;
