import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' hide Table;
import 'package:intl/intl.dart';

import '../../core/ai_access.dart';
import '../../core/build_switches.dart';
import '../../core/db/database.dart';
import '../../core/finance/own_transfers.dart';
import '../../core/finance/your_share.dart';
import '../../core/format.dart';
import '../../core/repeat.dart' show describeRepeat, occurrenceEnd, occurrences;
import '../airpods/aap.dart' show BudPart, Ctl;
import '../airpods/airpods_link.dart';
import '../connect/connections.dart';
import '../connect/mcp_client.dart';
import '../habits/habits_page.dart' show habitDueOn, habitStreak;
import '../made/made_builder.dart';
import '../made/made_model.dart';
import '../spaces/work_hours.dart' show WorkSchedule;
import '../wallet/pace.dart';
import '../wallet/wallet_model.dart';
import '../weather/weather_service.dart';
import 'ai_service.dart';
import '../../core/recently_deleted.dart';
import 'agent_activity.dart' show agentAreaOf, agentAreaOfTable;
import 'hub_agent.dart';
import 'mail_for_ai.dart';

/// Reads weather for a city; swapped in tests so nothing goes to the network.
typedef WeatherLookup = Future<Forecast> Function(City city);

/// The Hub agent's view of the app: read tools over every table, and "propose" tools that turn into
/// cards the user confirms. Nothing here writes to the database; [proposals] collects what the model
/// suggested, and only the user's Add runs [AgentAction.apply].
class HubTools {
  HubTools(
    this.db, {
    required this.access,
    this.currency = 'EUR',
    DateTime Function()? clock,
    this.weather,
    this.writes = true,
    this.numbers = false,
    this.connected,
    this.mail,
  }) : clock = clock ?? DateTime.now;

  final AppDatabase db;
  final String currency;
  final DateTime Function() clock;
  final WeatherLookup? weather;

  /// Whether the propose tools are offered (the agent), or only reading (Chat with "Use my Hub").
  final bool writes;

  /// What the owner lets the AI read and change (see ai_access.dart). What is off is not offered, and refused when it
  /// is asked for anyway.
  final AiAccess access;

  /// The parts that were asked for during this answer and are switched off, for the button under it.
  final refused = <String>{};

  /// The owner's email, to look at only. Null where it can't be reached.
  final MailForAi? mail;

  /// The apps the owner connected, when they may be used here.
  final Connections? connected;
  late final _apps = [
    for (final c in access.reads('connected') ? connected?.all ?? const <Connection>[] : const <Connection>[])
      if (!c.signedOut && c.usable.isNotEmpty) c,
  ];

  /// What the model proposed during this answer, in order.
  final proposals = <AgentAction>[];

  /// Amounts as plain numbers (12.5) for made apps, which add them up, instead of "€12.50" for a model.
  final bool numbers;

  Object _m(int cents) => numbers ? cents / 100 : money(cents, currency);
  static final _day = DateFormat('yyyy-MM-dd');
  static final _dayTime = DateFormat("yyyy-MM-dd'T'HH:mm");
  static String day(DateTime d) => _day.format(d);

  static const _date = {'type': 'string', 'description': 'YYYY-MM-DD'};
  static Map<String, Object?> _obj(Map<String, Object?> props, [List<String> required = const []]) => {
    'type': 'object',
    'properties': props,
    if (required.isNotEmpty) 'required': required,
  };

  /// The parts of the app each read tool looks in. One with several is offered while any of them is on, and leaves out
  /// the others itself.
  static const readAreas = {
    'get_calendar': ['calendar'],
    'get_tasks': ['tasks'],
    'get_transactions': ['money'],
    'get_money_summary': ['money'],
    'get_recurring': ['money'],
    'get_accounts': ['money'],
    'get_savings': ['money'],
    'get_investments': ['money'],
    if (hasAirPods) 'get_airpods': ['airpods'],
    'search_notes': ['notes'],
    'get_habits': ['tasks'],
    'get_shopping_list': ['shopping'],
    'get_spaces': ['spaces'],
    'get_work_log': ['spaces'],
    'get_applications': ['spaces'],
    'get_weather': ['weather'],
    'get_apps': ['apps'],
    'get_app_data': ['apps'],
    'get_recently_deleted': ['calendar', 'tasks', 'money', 'notes', 'shopping', 'spaces'],
    'search_hub': ['calendar', 'tasks', 'money', 'notes', 'shopping', 'spaces'],
    'list_mail': ['mail'],
    'search_mail': ['mail'],
    'open_mail': ['mail'],
  };

  /// Whether the tool [name] may be used at all.
  bool _open(String name) =>
      name.startsWith('propose_') ? _opensChange(_typeOfTool(name)) : (readAreas[name] ?? const []).any(access.reads);

  /// What is brought back can belong to any part, so that card is checked by what is on it.
  bool _opensChange(String type) =>
      type == 'bring_back' ? readAreas['get_recently_deleted']!.any(access.changes) : access.changes(agentAreaOf(type));

  /// What a model gets for something that is switched off.
  Map<String, Object?> _closed(Iterable<String> areas, {bool change = false}) {
    refused.addAll(areas);
    final names = areas.map((a) => aiAreaById(a)?.title ?? a).join(', ');
    return {
      if (change) 'proposed': false,
      'error':
          'The owner switched off ${change ? 'changes to ' : ''}this part of the app for you: $names. Say so plainly, '
          'and end your answer with [switch: ${areas.join(', ')}].',
    };
  }

  /// For an answer put together from several parts: which of them were left out.
  Map<String, Object?> _leftOut(String tool) {
    final shut = [
      for (final a in readAreas[tool]!)
        if (!access.reads(a)) '${aiAreaById(a)!.title} ($a)',
    ];
    return {if (shut.isNotEmpty) 'switchedOffForYou': shut};
  }

  static final readTools = [
    AiTool(
      'get_calendar',
      'Events between two dates from every calendar, including imported and subscribed calendars, repeating '
          'events (expanded to each date) and all-day events. Use it for any question about plans, the week, '
          'the next days or a date. Defaults to today and the next 14 days.',
      _obj({
        'from': {..._date, 'description': 'First day, YYYY-MM-DD. Default today.'},
        'to': {..._date, 'description': 'Last day included, YYYY-MM-DD. Default 14 days after from.'},
        'query': {'type': 'string', 'description': 'Only events whose title, place or notes contain this.'},
      }),
    ),
    AiTool(
      'get_tasks',
      'To-dos, with and without a due date, including those in spaces. Default: every open task.',
      _obj({
        'status': {
          'type': 'string',
          'enum': ['open', 'done', 'all'],
        },
        'due_from': _date,
        'due_to': _date,
        'query': {'type': 'string'},
      }),
    ),
    AiTool(
      'get_transactions',
      'Wallet entries (expenses, income, subscription payments, taxes, transfers) between two dates, with '
          'totals by category. Default: this month so far. Totals leave out money moved between the person\'s '
          'own accounts (entries marked betweenOwnAccounts); never count those as income or spending.',
      _obj({
        'from': _date,
        'to': {..._date, 'description': 'Last day included.'},
        'category': {'type': 'string'},
        'kind': {
          'type': 'string',
          'enum': ['expense', 'income', 'subscription', 'tax', 'transfer'],
        },
        'account': {'type': 'string'},
        'query': {'type': 'string', 'description': 'Text in the note, e.g. a shop name.'},
        'limit': {'type': 'integer', 'description': 'Most entries to list, default 80.'},
      }),
    ),
    AiTool(
      'get_money_summary',
      'One month of money: income, spending by category and kind, budgets and how much of each is used, '
          'the monthly spending target, recurring bills still to come, and the month before for comparison.',
      _obj({
        'month': {'type': 'string', 'description': 'YYYY-MM. Default this month.'},
      }),
    ),
    const AiTool(
      'get_recurring',
      'Every recurring payment, subscription and recurring income in Wallet: amount, how often, next date, '
          'account, whether it is active, and the monthly totals.',
    ),
    const AiTool(
      'get_accounts',
      'Bank accounts and cards with their current balance (when set) and this month in and out.',
    ),
    const AiTool(
      'get_savings',
      'Savings goals (target, saved so far, deadline) and purchase goals, things the user is saving up to buy '
          '(price, put aside, what is left, target date, what is needed per month and week, on track or not), '
          'plus recent moves.',
    ),
    const AiTool('get_investments', 'Investments: each holding with units, value, invested and gain.'),
    if (hasAirPods)
      const AiTool(
        'get_airpods',
        'The AirPods connected to this phone: battery of each bud and the case, listening mode, whether each bud '
            'is in an ear, and the settings they report.',
      ),
    AiTool(
      'search_notes',
      'Notes, newest first, with their text. Without a query, the most recent ones. A long note comes with only its '
          'start and "cut": give its id to read all of it, which is needed before its text can be replaced.',
      _obj({
        'id': {'type': 'integer', 'description': 'One note, in full.'},
        'query': {'type': 'string'},
        'limit': {'type': 'integer', 'description': 'Default 15.'},
      }),
    ),
    AiTool(
      'get_habits',
      'Habits with their schedule, streak, and which recent days were done.',
      _obj({
        'days': {'type': 'integer', 'description': 'How many past days to show, default 14.'},
      }),
    ),
    const AiTool('get_shopping_list', 'The shopping list: items still to buy and items bought.'),
    const AiTool(
      'get_spaces',
      'Spaces (such as University, Job, Lab research): their saved notes and links, open tasks, and '
          'important dates (exams, deadlines, shifts) from the space\'s calendar for the next 90 days.',
    ),
    AiTool(
      'get_work_log',
      'The work log: days worked, from home, off, holiday or sick, with hours. Default: this month.',
      _obj({'from': _date, 'to': _date}),
    ),
    const AiTool('get_applications', 'Internship and job applications: company, role, status, deadlines.'),
    AiTool(
      'get_weather',
      'Current weather and the forecast for the next days for the saved cities.',
      _obj({
        'city': {'type': 'string', 'description': 'A saved city name. Default the first one.'},
      }),
    ),
    const AiTool(
      'get_apps',
      'The small apps the user had Ember make: name, what each does, and the lists it keeps with their fields.',
    ),
    AiTool(
      'get_app_data',
      'What one of those apps saved. With list, the records of that list, newest first; without, its other values.',
      _obj(
        {
          'app': {'type': 'string', 'description': 'The app name or id from get_apps.'},
          'list': {'type': 'string', 'description': 'A list name from get_apps.'},
          'limit': {'type': 'integer', 'description': 'Most records, default 50.'},
        },
        ['app'],
      ),
    ),
    AiTool(
      'get_recently_deleted',
      'What was deleted in the last $keepDeletedDays days, by the user or through sync, newest first: the id to bring it '
          'back with, what kind of thing it is, its name and when it was deleted. Use it when something is missing or '
          'the user wants something back.',
      _obj({
        'query': {'type': 'string', 'description': 'Only things whose name contains this.'},
        'kind': {
          'type': 'string',
          'enum': ['Task', 'Note', 'Event', 'Shopping', 'Habit', 'Space', 'Wallet entry', 'Recurring payment', 'Goal'],
        },
        'limit': {'type': 'integer', 'description': 'Default 60.'},
      }),
    ),
    AiTool(
      'search_hub',
      'Searches everything at once: notes, tasks, events (the next ones, and the latest past ones), wallet entries (two years), '
          'recurring payments, shopping and space items. Use it to find when or where something was.',
      _obj(
        {
          'query': {'type': 'string'},
        },
        ['query'],
      ),
    ),
  ];

  /// Offered only with mail switched on and a mailbox to look in. None of them changes anything there.
  static final mailTools = [
    AiTool(
      'list_mail',
      'The newest emails in the inbox: id, sender, subject, date and whether it was read. Not their text.',
      _obj({
        'unread_only': {'type': 'boolean'},
        'limit': {'type': 'integer', 'description': 'Default 20.'},
      }),
    ),
    AiTool(
      'search_mail',
      'Finds emails in the inbox by sender or subject, newest first. Not their text.',
      _obj(
        {
          'query': {'type': 'string', 'description': 'One name or a word from the subject.'},
          'since': _date,
        },
        ['query'],
      ),
    ),
    AiTool(
      'open_mail',
      'The text of one email. Open only what the question needs. It stays unread.',
      _obj(
        {
          'id': {'type': 'string', 'description': 'The id from list_mail or search_mail.'},
        },
        ['id'],
      ),
    ),
  ];

  static const _id = {'type': 'integer', 'description': 'The id from a read tool.'};
  static const _time = {'type': 'string', 'description': 'YYYY-MM-DDTHH:MM, or YYYY-MM-DD for all day.'};
  static const _occurrence = {
    'type': 'string',
    'description': 'For a repeating event: the date of the one that is meant, YYYY-MM-DD, from get_calendar.',
  };
  static const _which = {
    'type': 'string',
    'enum': ['one', 'following', 'all'],
    'description': 'For a repeating event: only that date, that date and the ones after it, or every one.',
  };
  static const _clock = {'type': 'string', 'description': 'HH:MM, 24 hour.'};
  static const _saved = 'The user sees a card and it is saved only when they tap it.';

  static final writeTools = [
    AiTool(
      'propose_expense',
      'Proposes logging money spent. $_saved',
      _obj(
        {
          'amount': {'type': 'number'},
          'category': {'type': 'string', 'description': 'One of the expense categories.'},
          'note': {'type': 'string'},
          'date': _date,
          'account': {'type': 'string'},
        },
        ['amount'],
      ),
    ),
    AiTool(
      'propose_income',
      'Proposes logging money received. $_saved',
      _obj(
        {
          'amount': {'type': 'number'},
          'category': {'type': 'string'},
          'note': {'type': 'string'},
          'date': _date,
          'account': {'type': 'string'},
        },
        ['amount'],
      ),
    ),
    AiTool(
      'propose_edit_entry',
      'Proposes correcting a payment or income that is already in Wallet: amount, category, note, date or account. '
          'Give only what changes. $_saved',
      _obj(
        {
          'id': {'type': 'integer', 'description': 'The id from get_transactions.'},
          'amount': {'type': 'number'},
          'category': {'type': 'string'},
          'note': {'type': 'string'},
          'date': _date,
          'account': {'type': 'string'},
        },
        ['id'],
      ),
    ),
    AiTool(
      'propose_delete_entry',
      'Proposes deleting a payment or income from Wallet. Only when the user asks to delete or remove it. $_saved',
      _obj(
        {
          'id': {'type': 'integer', 'description': 'The id from get_transactions.'},
        },
        ['id'],
      ),
    ),
    AiTool(
      'propose_task',
      'Proposes a new to-do. Give remind for a notification at that moment: this is how "remind me at 5" or '
          '"remind me tomorrow" is done. For "remind me in 10 minutes" use propose_timer instead. Reminders are '
          'never calendar events. $_saved',
      _obj(
        {
          'title': {'type': 'string'},
          'due': _date,
          'remind': {'type': 'string', 'description': 'YYYY-MM-DDTHH:MM, local time.'},
          'important': {'type': 'boolean'},
        },
        ['title'],
      ),
    ),
    AiTool(
      'propose_edit_task',
      'Proposes changing an open task: rename it, move its due date (reschedule), clear the date, star it or '
          'change its details. Give only what changes. $_saved',
      _obj(
        {
          'id': _id,
          'title': {'type': 'string', 'description': 'New title.'},
          'due': {..._date, 'description': 'New due date, YYYY-MM-DD.'},
          'clear_due': {'type': 'boolean', 'description': 'True to take the due date away.'},
          'important': {'type': 'boolean'},
          'details': {'type': 'string'},
        },
        ['id'],
      ),
    ),
    AiTool(
      'propose_complete_task',
      'Proposes ticking off an open task. Give its id from get_tasks. $_saved',
      _obj(
        {
          'id': _id,
          'title': {'type': 'string'},
        },
        ['id'],
      ),
    ),
    AiTool(
      'propose_delete_task',
      'Proposes deleting a task for good. Only when the user asks to delete or remove it. $_saved',
      _obj({'id': _id}, ['id']),
    ),
    AiTool(
      'propose_bring_back',
      'Proposes bringing back deleted things, all on one card. Give their ids from get_recently_deleted. $_saved',
      _obj(
        {
          'ids': {
            'type': 'array',
            'items': {'type': 'integer'},
          },
        },
        ['ids'],
      ),
    ),
    AiTool(
      'propose_event',
      'Proposes a new calendar event. $_saved',
      _obj(
        {
          'title': {'type': 'string'},
          'start': _time,
          'end': {..._time, 'description': 'Default one hour after start. For all day, the last day, included.'},
          'allDay': {'type': 'boolean'},
          'location': {'type': 'string'},
          'calendar': {
            'type': 'string',
            'description': 'Which calendar, by name (from get_calendar), e.g. Personal, Work, Study. Default Personal.',
          },
          'repeat': {
            'type': 'string',
            'enum': ['none', 'daily', 'weekly', 'biweekly', 'monthly', 'yearly', 'custom'],
          },
          'rule': {
            'type': 'string',
            'description':
                'With repeat custom, an RRULE such as FREQ=WEEKLY;BYDAY=TU,TH;UNTIL=20270630 or '
                'FREQ=MONTHLY;BYDAY=-1FR. With another repeat only its end: UNTIL=20270630 or COUNT=10.',
          },
          'remind_minutes': {'type': 'integer', 'description': 'Reminder this many minutes before.'},
          'notes': {'type': 'string'},
        },
        ['title', 'start'],
      ),
    ),
    AiTool(
      'propose_edit_event',
      'Proposes changing an event: move it to another time or day (reschedule), rename it, change the place or '
          'calendar. Give only what changes; a new start keeps the length. For a repeating event also give '
          'occurrence and which; ask when it is not clear which dates are meant. '
          'Events from imported calendars cannot be changed. $_saved',
      _obj(
        {
          'id': _id,
          'title': {'type': 'string'},
          'start': _time,
          'end': {..._time, 'description': 'For all day, the last day, included.'},
          'allDay': {'type': 'boolean'},
          'location': {'type': 'string'},
          'calendar': {'type': 'string'},
          'occurrence': _occurrence,
          'which': _which,
        },
        ['id'],
      ),
    ),
    AiTool(
      'propose_delete_event',
      'Proposes deleting an event. Only when the user asks to delete, cancel or remove it. For a repeating event '
          'also give occurrence and which. $_saved',
      _obj({'id': _id, 'occurrence': _occurrence, 'which': _which}, ['id']),
    ),
    AiTool(
      'propose_note',
      'Proposes a new note. $_saved',
      _obj(
        {
          'title': {'type': 'string'},
          'body': {'type': 'string'},
        },
        ['body'],
      ),
    ),
    AiTool(
      'propose_edit_note',
      'Proposes changing a note: add text at the end (append), or replace its title or text. Prefer append '
          'unless the user wants it rewritten. $_saved',
      _obj(
        {
          'id': {'type': 'integer', 'description': 'The id from search_notes.'},
          'append': {'type': 'string', 'description': 'Text to add on a new line at the end.'},
          'title': {'type': 'string', 'description': 'New title.'},
          'body': {'type': 'string', 'description': 'New full text, replacing the old.'},
        },
        ['id'],
      ),
    ),
    AiTool(
      'propose_shopping',
      'Proposes an item for the shopping list. Call it once per item. $_saved',
      _obj(
        {
          'name': {'type': 'string'},
          'quantity': {'type': 'string'},
        },
        ['name'],
      ),
    ),
    AiTool(
      'propose_recurring',
      'Proposes a new recurring payment, subscription or recurring income. $_saved',
      _obj(
        {
          'name': {'type': 'string'},
          'amount': {'type': 'number'},
          'kind': {
            'type': 'string',
            'enum': ['payment', 'income'],
          },
          'category': {'type': 'string'},
          'period_months': {'type': 'integer', 'description': '1 monthly, 3 quarterly, 12 yearly.'},
          'next_date': _date,
          'account': {'type': 'string'},
        },
        ['name', 'amount'],
      ),
    ),
    AiTool(
      'propose_edit_recurring',
      'Proposes changing a recurring payment or subscription: new price, period, next date, category, account, '
          'or pausing (active false) and resuming it. Give only what changes. $_saved',
      _obj(
        {
          'id': {'type': 'integer', 'description': 'The id from get_recurring.'},
          'name': {'type': 'string'},
          'amount': {'type': 'number'},
          'period_months': {'type': 'integer'},
          'next_date': _date,
          'category': {'type': 'string'},
          'account': {'type': 'string'},
          'active': {'type': 'boolean'},
        },
        ['id'],
      ),
    ),
    AiTool(
      'propose_savings_deposit',
      'Proposes putting money into a savings or purchase goal (or taking it out with withdraw true). $_saved',
      _obj(
        {
          'goal': {'type': 'string', 'description': 'The goal name from get_savings.'},
          'amount': {'type': 'number'},
          'withdraw': {'type': 'boolean'},
          'note': {'type': 'string'},
          'date': _date,
        },
        ['goal', 'amount'],
      ),
    ),
    AiTool(
      'propose_purchase_goal',
      'Proposes a purchase goal in Wallet > Goals: something the user wants to buy and saves up for, with its '
          'price and an optional date to buy it by. Money goes in later with propose_savings_deposit. $_saved',
      _obj(
        {
          'name': {'type': 'string', 'description': 'What it is, such as "New laptop".'},
          'amount': {'type': 'number', 'description': 'The price.'},
          'date': {..._date, 'description': 'When they want to buy it. Leave out when there is no date.'},
          'link': {'type': 'string', 'description': 'Where to buy it, when the user gives one.'},
          'note': {'type': 'string'},
        },
        ['name', 'amount'],
      ),
    ),
    AiTool(
      'propose_budget_target',
      'Proposes the monthly spending budget in Wallet (the target the month is paced against). 0 removes it. $_saved',
      _obj(
        {
          'amount': {'type': 'number', 'description': 'Per month.'},
        },
        ['amount'],
      ),
    ),
    AiTool(
      'propose_work_hours',
      'Proposes logging a day in the Job work log: worked, from home, day off, holiday, sick or public holiday, '
          'with hours or start and end times. One call per day. Replaces what that day had. $_saved',
      _obj(
        {
          'date': _date,
          'status': {
            'type': 'string',
            'enum': ['work', 'remote', 'off', 'holiday', 'sick', 'public'],
            'description': 'Default work.',
          },
          'hours': {'type': 'number', 'description': 'Hours worked. Leave out for a normal day or with start and end.'},
          'start': _clock,
          'end': _clock,
          'break_minutes': {'type': 'integer'},
          'note': {'type': 'string'},
        },
        ['date'],
      ),
    ),
    AiTool(
      'propose_space_date',
      'Proposes an important date (exam, deadline, shift, hand-in) in a space such as University or Job. It goes '
          'into that space\'s calendar with a reminder. $_saved',
      _obj(
        {
          'space': {'type': 'string', 'description': 'The space name from get_spaces.'},
          'title': {'type': 'string'},
          'date': _date,
          'end_date': {..._date, 'description': 'Last day, for something that spans days.'},
          'time': {..._clock, 'description': 'Only when it has a time.'},
          'notes': {'type': 'string'},
        },
        ['space', 'title', 'date'],
      ),
    ),
    AiTool(
      'propose_alarm',
      'Proposes an alarm on this device ("wake me at 7", "alarm every weekday at 6:30"). $_saved',
      _obj(
        {
          'time': {'type': 'string', 'description': '24-hour HH:MM.'},
          'label': {'type': 'string'},
          'days': {
            'type': 'string',
            'description': 'Empty for once; or "weekdays", "weekends", "daily", or day names like "mon wed fri".',
          },
        },
        ['time'],
      ),
    ),
    AiTool(
      'propose_timer',
      'Proposes starting a countdown timer that rings like an alarm ("timer 10 minutes", "focus 25", "remind me in 2 minutes"). $_saved',
      _obj({
        'minutes': {'type': 'integer'},
        'seconds': {'type': 'integer'},
        'label': {'type': 'string', 'description': 'Shown when it rings, such as "Pasta".'},
      }, []),
    ),
    if (hasAirPods)
      AiTool(
        'propose_airpods_mode',
        'Proposes switching the AirPods listening mode, for example to noise cancellation on a train. $_saved',
        _obj(
          {
            'mode': {
              'type': 'string',
              'enum': ['off', 'noise_cancellation', 'transparency', 'adaptive'],
            },
          },
          ['mode'],
        ),
      ),
    AiTool(
      'propose_app',
      'Proposes making a new app for the user: a tracker, tool, planner, quiz or game that lives in Ember. A builder '
          'writes it from your description alone, which takes a few minutes after they tap Build. $_saved',
      _obj(
        {
          'name': {'type': 'string', 'description': 'Short, at most 20 characters.'},
          'what': {
            'type': 'string',
            'description':
                'Everything the builder needs: what the app shows, what can be added, edited and deleted, how things '
                'are worked out, which parts of Ember or which websites it uses, and every wish the user had.',
          },
        },
        ['name', 'what'],
      ),
    ),
    AiTool(
      'propose_edit_app',
      'Proposes changing an app Ember made: add a feature, change how it looks, fix something. What the user saved in '
          'it stays. $_saved',
      _obj(
        {
          'app': {'type': 'string', 'description': 'The app name or id from get_apps.'},
          'change': {'type': 'string', 'description': 'What should be different, in full.'},
        },
        ['app', 'change'],
      ),
    ),
    AiTool(
      'propose_app_record',
      'Proposes adding one record to a list an app keeps, such as a set in a gym log. Read get_apps first and give '
          'the same fields its records have. $_saved',
      _obj(
        {
          'app': {'type': 'string', 'description': 'The app name or id from get_apps.'},
          'list': {'type': 'string', 'description': 'The list name from get_apps.'},
          'values': {'type': 'object', 'description': 'The fields, without id and createdAt.'},
        },
        ['app', 'list', 'values'],
      ),
    ),
    AiTool(
      'propose_mail_draft',
      'Prepares an email for the user. They see it in the mail page, change what they want and send it themselves: '
          'you can never send mail. $_saved',
      _obj(
        {
          'to': {'type': 'string', 'description': 'An address. Leave out with reply_to, or when it is not known.'},
          'reply_to': {'type': 'string', 'description': 'The id of the email it answers.'},
          'subject': {'type': 'string'},
          'body': {'type': 'string'},
        },
        ['body'],
      ),
    ),
    AiTool(
      'propose_habit_done',
      'Proposes ticking a habit off for a day. $_saved',
      _obj(
        {
          'name': {'type': 'string', 'description': 'The habit name from get_habits.'},
          'date': {..._date, 'description': 'Default today.'},
        },
        ['name'],
      ),
    ),
  ];

  List<AiTool> get tools => [
    for (final t in [...readTools, if (mail != null) ...mailTools, if (writes) ...writeTools])
      if (_open(t.name)) t,
    if (_apps.isNotEmpty) ...appTools,
  ];

  static final appTools = [
    AiTool(
      McpForAgent.look,
      'How to use an app the user connected: what an action does and the exact input it takes. Call it before '
      '${McpForAgent.use}, with only the actions you need.',
      _obj(
        {
          'app': {'type': 'string', 'description': 'The id of the connected app.'},
          'actions': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': 'Names of actions from the list of connected apps.',
          },
        },
        ['app', 'actions'],
      ),
    ),
    AiTool(
      McpForAgent.use,
      'Does one thing in an app the user connected. Looking things up runs at once. Anything that changes or sends '
      'something becomes a card that runs only when the user taps it. Send the app only what it needs for this.',
      _obj(
        {
          'app': {'type': 'string'},
          'action': {'type': 'string'},
          'input': {'type': 'object', 'description': 'As ${McpForAgent.look} describes it.'},
        },
        ['app', 'action'],
      ),
    ),
  ];

  /// What is going on, for the line shown while the model works.
  String doing(String tool, Map<String, dynamic> args) {
    if (tool == McpForAgent.look || tool == McpForAgent.use) {
      return _apps.where((c) => c.id == '${args['app']}').firstOrNull?.name ?? '';
    }
    return labelFor(tool);
  }

  static String _typeOfTool(String name) {
    final what = name.startsWith('propose_') ? name.substring(8) : name;
    return _proposeTypes[what] ?? what;
  }

  /// A few words for the "Looked at" line under an answer.
  static String labelFor(String tool) => switch (tool) {
    'get_calendar' => 'calendar',
    'get_tasks' => 'tasks',
    McpForAgent.use => 'connected apps',
    'get_transactions' => 'transactions',
    'get_money_summary' => 'spending',
    'get_recurring' => 'recurring payments',
    'get_accounts' => 'accounts',
    'get_savings' => 'savings',
    'get_investments' => 'investments',
    'search_notes' => 'notes',
    'get_habits' => 'habits',
    'get_shopping_list' => 'shopping list',
    'get_recently_deleted' => 'recently deleted',
    'get_spaces' => 'spaces',
    'get_work_log' => 'work log',
    'get_applications' => 'applications',
    'get_weather' => 'weather',
    'get_airpods' => hasAirPods ? 'AirPods' : tool,
    'list_mail' || 'search_mail' || 'open_mail' => 'mail',
    'get_apps' || 'get_app_data' => 'your apps',
    'search_hub' => 'search',
    _ => tool.startsWith('propose_') ? '' : tool,
  };

  /// AirPods state; swapped in tests.
  AirPodsController Function()? airPodsSource = hasAirPods ? () => AirPodsController.instance : null;

  Map<String, Object?> airPods() {
    if (!hasAirPods) return const {'available': false};
    final c = airPodsSource!();
    if (!c.supported) return {'available': false, 'why': 'AirPods controls only work in Ember on Android.'};
    if (!c.connected) return {'connected': false, 'name': c.name};
    String? b(BudPart p) {
      final l = c.battery[p];
      return l == null ? null : '${l.percent}%${l.charging ? ' charging' : ''}';
    }

    return {
      'connected': true,
      'name': c.name,
      'battery': {
        'left': ?b(BudPart.left),
        'right': ?b(BudPart.right),
        'case': ?b(BudPart.caseBox),
        'headset': ?b(BudPart.headset),
      },
      'mode': ?c.mode?.label,
      'left_bud': c.left.label,
      'right_bud': c.right.label,
      if (c.has(Ctl.conversation)) 'conversation_awareness': c.isOn(Ctl.conversation),
      'summary': c.summary(),
    };
  }

  /// Longest stretch of calendar read at once.
  static const maxCalendarDays = 800;

  /// Runs one tool and returns JSON for the model.
  Future<String> run(String name, Map<String, dynamic> args) async {
    try {
      final out = await _run(name, args);
      return jsonEncode(out);
    } catch (e) {
      return jsonEncode({'error': 'Could not read that: $e'});
    }
  }

  Future<Object?> _run(String name, Map<String, dynamic> a) async {
    String? s(String k) {
      final v = a[k]?.toString().trim();
      return v == null || v.isEmpty ? null : v;
    }

    // Models also send numbers as text ("20") or with a fraction.
    int n(String k, int usual, int most) {
      final v = a[k] is num ? a[k] as num : num.tryParse('${a[k] ?? ''}'.trim());
      return v == null || !v.isFinite ? usual : v.toInt().clamp(1, most);
    }

    final areas = readAreas[name];
    if (areas != null && !_open(name)) return _closed(areas);

    final today = dateOnly(clock());
    switch (name) {
      case 'list_mail' when mail != null:
        return mail!.list(unreadOnly: a['unread_only'] == true, limit: n('limit', 20, 50));
      case 'search_mail' when mail != null:
        return mail!.search(s('query') ?? '', since: _parseDay(s('since')));
      case 'open_mail' when mail != null:
        return mail!.open(s('id') ?? '');
      case 'get_calendar':
        final from = _parseDay(s('from')) ?? today;
        var to = _parseDay(s('to')) ?? addDays(from, 14);
        // Every repeating event is written out for every date, so "all of it" is cut to what a question can need.
        final last = addDays(from, maxCalendarDays);
        if (to.isAfter(last)) to = last;
        return events(from, addDays(to, 1), query: s('query'));
      case 'get_tasks':
        return tasks(
          status: s('status') ?? 'open',
          from: _parseDay(s('due_from')),
          to: _parseDay(s('due_to')),
          query: s('query'),
        );
      case 'get_recently_deleted':
        return recentlyDeleted(query: s('query'), kind: s('kind'), limit: n('limit', 60, 300));
      case 'get_transactions':
        final from = _parseDay(s('from')) ?? DateTime(today.year, today.month);
        final to = _parseDay(s('to')) ?? today;
        return transactions(
          from,
          addDays(to, 1),
          category: s('category'),
          kind: s('kind'),
          account: s('account'),
          query: s('query'),
          limit: n('limit', 80, 500),
        );
      case 'get_money_summary':
        final m = RegExp(r'^(\d{4})-(\d{1,2})').firstMatch(s('month') ?? '');
        return moneySummary(
          m == null ? DateTime(today.year, today.month) : DateTime(int.parse(m[1]!), int.parse(m[2]!)),
        );
      case 'get_recurring':
        return recurring();
      case 'get_accounts':
        return accounts();
      case 'get_savings':
        return savings();
      case 'get_investments':
        return investments();
      case 'search_notes':
        return notes(id: int.tryParse(s('id') ?? ''), query: s('query'), limit: n('limit', 15, 60));
      case 'get_habits':
        return habits(days: n('days', 14, 120));
      case 'get_shopping_list':
        return shopping();
      case 'get_spaces':
        return spaces();
      case 'get_apps':
        return apps();
      case 'get_app_data':
        return appData(s('app') ?? '', list: s('list'), limit: n('limit', 50, 300));
      case 'get_work_log':
        final from = _parseDay(s('from')) ?? DateTime(today.year, today.month);
        final to = _parseDay(s('to')) ?? DateTime(today.year, today.month + 1, 0);
        return workLog(from, addDays(to, 1));
      case 'get_applications':
        return applications();
      case 'get_weather':
        return weatherFor(s('city'));
      case 'search_hub':
        return search(s('query') ?? '');
      case 'get_airpods':
        return airPods();
    }
    if (name == McpForAgent.look || name == McpForAgent.use) {
      if (!access.reads('connected')) return _closed(const ['connected']);
      if (_apps.isNotEmpty) return await _connected(name, a);
    }
    // Only the tools on offer: a card for a connected app is made in [_connected], where its name and words are real.
    if (writes && writeTools.any((t) => t.name == name)) return await _propose(name.substring(8), a);
    return {'error': 'There is no tool called $name.'};
  }

  Future<Map<String, Object?>> _connected(String tool, Map<String, dynamic> a) async {
    final c = _apps.where((c) => c.id == '${a['app']}').firstOrNull;
    if (c == null) return {'error': 'The connected apps are: ${_apps.map((c) => c.id).join(', ')}'};
    if (tool == McpForAgent.look) {
      final names = a['actions'];
      return McpForAgent.details(c, [for (final n in names is List ? names : const []) '$n']);
    }
    final t = c.tool('${a['action']}');
    if (t == null || c.useOf(t) == McpUse.off) return McpForAgent.details(c, const ['-']);
    final input = a['input'] is Map ? (a['input'] as Map).cast<String, Object?>() : const <String, Object?>{};
    if (c.useOf(t) == McpUse.ask) {
      if (!writes) return {'error': 'This is only possible with Ember agent, where the user confirms it.'};
      return _propose('connected_app', {
        'app': c.id,
        'action': t.name,
        'input': input,
        'app_name': c.name,
        'what': t.label,
      });
    }
    try {
      return McpForAgent.answer(c, await connected!.run(c, t.name, input));
    } on McpException catch (e) {
      return {'from': c.name, 'error': e.message};
    }
  }

  /// The card type each propose_ tool makes.
  static const _proposeTypes = {
    'complete_task': 'complete',
    'savings_deposit': 'saving',
    'work_hours': 'work_day',
    'habit_done': 'habit',
    'airpods_mode': 'airpods',
  };

  Future<Map<String, Object?>> recentlyDeleted({String? query, String? kind, int limit = 60}) async {
    final all = [
      for (final d in await db.recentlyDeleted())
        if (access.reads(agentAreaOfTable(d.tbl)))
          (d, deletedKind(d.tbl, (jsonDecode(d.data) as Map).cast<String, Object?>())),
    ];
    final found = [
      for (final (d, k) in all)
        if ((query == null || d.label.toLowerCase().contains(query.toLowerCase())) &&
            (kind == null || k.toLowerCase().endsWith(kind.toLowerCase())))
          (d, k),
    ];
    return {
      'total': found.length,
      'deleted': [
        for (final (d, k) in found.take(limit))
          {
            'id': d.id,
            'kind': k,
            'name': _clip(d.label, 120),
            'deletedAt': _dayTime.format(DateTime.fromMillisecondsSinceEpoch(d.at)),
          },
      ],
      if (found.length > limit) 'more': found.length - limit,
      ..._leftOut('get_recently_deleted'),
    };
  }

  Future<Map<String, Object?>> _propose(String what, Map<String, dynamic> a) async {
    final fields = Map<String, dynamic>.of(a)..removeWhere((k, _) => AgentAction.ownFields.contains(k));
    final type = _proposeTypes[what] ?? what;
    if (fields.containsKey('next_date')) fields['next'] = fields.remove('next_date');
    if (fields.containsKey('period_months')) fields['period'] = fields.remove('period_months');
    final action = AgentAction(type, fields);
    if (!_opensChange(type)) {
      return _closed(type == 'bring_back' ? readAreas['get_recently_deleted']! : [agentAreaOf(type)], change: true);
    }
    // The address of who wrote comes from the email itself, not from the model.
    if (type == 'mail_draft') {
      final answers = mail?.draftFor('${fields.remove('reply_to') ?? ''}');
      if (answers != null) fields.addAll(answers);
    }
    if (!AgentAction.types.contains(type) || !action.valid) {
      return {'proposed': false, 'error': 'Something needed is missing, so nothing was proposed.'};
    }
    if (type == 'edit_note' && '${fields['body'] ?? ''}'.trim().isNotEmpty) {
      final seen = _readNotes[action.id];
      if (seen == null) {
        return {
          'proposed': false,
          'error':
              'Replacing the text of a note needs all of it read first: call search_notes with its id. To only add '
              'something, use append.',
        };
      }
      fields['seen'] = seen;
    }
    if (type == 'bring_back') {
      final shut = {
        for (final d in await action.deletedItems(db))
          if (!access.changes(agentAreaOfTable(d.tbl))) agentAreaOfTable(d.tbl),
      };
      if (shut.isNotEmpty) return _closed(shut, change: true);
    }
    final problem = await action.resolve(db, now: clock());
    if (problem != null) return {'proposed': false, 'error': problem};
    proposals.add(action);
    final detail = action.detailIn(currency);
    return {
      'proposed': true,
      'card': '${action.label}: ${action.summaryIn(currency)}${detail == null ? '' : ' ($detail)'}',
      'note':
          'The user sees this as a card with a ${action.verb} button; nothing changes until they tap it. '
          'Do not say it is done.',
    };
  }

  static DateTime? _parseDay(String? v) {
    if (v == null) return null;
    final d = DateTime.tryParse(v);
    return d == null ? null : dateOnly(d);
  }

  // Calendar

  Future<Map<String, Object?>> events(DateTime from, DateTime to, {String? query, int limit = 300}) async {
    final cals = {for (final c in await db.watchCalendars().first) c.id: c};
    final rows =
        await (db.select(db.events)..where(
              (e) =>
                  e.start.isSmallerThanValue(to) & (e.end.isBiggerOrEqualValue(from) | e.repeat.equals('none').not()),
            ))
            .get();
    final q = query?.toLowerCase();
    final out = <(DateTime, Map<String, Object?>)>[];
    for (final e in rows) {
      if (q != null && !'${e.title} ${e.location} ${e.notes}'.toLowerCase().contains(q)) continue;
      final cal = cals[e.calendarId];
      for (final start in occurrences(e, from, to)) {
        final end = occurrenceEnd(e, start);
        final lastDay = e.allDay ? addDays(dateOnly(end), -1) : null;
        out.add((
          start,
          {
            'id': e.id,
            'title': e.title,
            if (e.allDay) 'date': day(start) else 'start': _dayTime.format(start),
            if (e.allDay && lastDay != null && lastDay.isAfter(start)) 'until': day(lastDay),
            if (!e.allDay) 'end': _dayTime.format(end),
            if (e.allDay) 'allDay': true,
            'weekday': DateFormat.EEEE().format(start),
            if (e.location.isNotEmpty) 'location': e.location,
            if (e.notes.trim().isNotEmpty) 'notes': _clip(e.notes, 200),
            if (e.repeat != 'none') 'repeats': describeRepeat(e.repeat, e.rule),
            if (cal != null) 'calendar': cal.name,
            if (cal != null && !cal.visible) 'hiddenCalendar': true,
            if (cal?.fixed ?? false) 'readOnly': true,
          },
        ));
      }
    }
    out.sort((a, b) => a.$1.compareTo(b.$1));
    return {
      'from': day(from),
      'to': day(addDays(to, -1)),
      'count': out.length,
      'events': [for (final o in out.take(limit)) o.$2],
      if (out.length > limit) 'more': out.length - limit,
      'calendars': [
        for (final c in cals.values) {'name': c.name, if (c.fixed) 'imported': true, if (!c.visible) 'hidden': true},
      ],
    };
  }

  // Tasks

  Future<Map<String, Object?>> tasks({String status = 'open', DateTime? from, DateTime? to, String? query}) async {
    final spaceNames = {
      if (access.reads('spaces'))
        for (final s in await db.watchSpaces().first) s.id: s.name,
    };
    final today = dateOnly(clock());
    final q = query?.toLowerCase();
    final all = await db.watchTodos().first;
    final list = all.where((t) {
      if (status == 'open' && t.done) return false;
      if (status == 'done' && !t.done) return false;
      if (from != null && (t.due == null || t.due!.isBefore(from))) return false;
      if (to != null && (t.due == null || t.due!.isAfter(to))) return false;
      if (q != null && !'${t.title} ${t.details}'.toLowerCase().contains(q)) return false;
      return true;
    }).toList();
    return {
      'count': list.length,
      'tasks': [
        for (final t in list.take(150))
          {
            'id': t.id,
            'title': t.title,
            if (t.details.trim().isNotEmpty) 'details': _clip(t.details, 200),
            'due': t.due == null ? null : day(t.due!),
            if (t.due != null && !t.done && dateOnly(t.due!).isBefore(today)) 'overdue': true,
            if (t.important) 'important': true,
            if (t.remindAt != null) 'remind': _dayTime.format(t.remindAt!),
            if (t.repeat != 'none') 'repeats': t.repeat,
            if (t.spaceId != null && spaceNames[t.spaceId] != null) 'space': spaceNames[t.spaceId],
            if (t.done) 'done': t.completedAt == null ? true : day(t.completedAt!),
          },
      ],
      if (list.length > 150) 'more': list.length - 150,
    };
  }

  // Money

  Future<Map<String, Object?>> transactions(
    DateTime from,
    DateTime to, {
    String? category,
    String? kind,
    String? account,
    String? query,
    int limit = 80,
  }) async {
    await refreshOwnTransfers(db);
    final all = await db.watchEntries(from, to).first;
    final list = all.where((e) {
      if (category != null && e.category.toLowerCase() != category.toLowerCase()) return false;
      if (kind != null && e.kind.name != kind) return false;
      if (account != null && e.account.toLowerCase() != account.toLowerCase()) return false;
      if (query != null && !'${e.note} ${e.category}'.toLowerCase().contains(query.toLowerCase())) return false;
      return true;
    }).toList();
    final sum = MonthSummary(list);
    final top = sum.byCategory.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    return {
      'from': day(from),
      'to': day(addDays(to, -1)),
      'count': list.length,
      'income': _m(sum.income),
      'spent': _m(sum.out),
      if (sum.ownTransfers > 0) 'movedBetweenOwnAccounts': _m(sum.ownTransfers),
      'byCategory': {for (final e in top) e.key: _m(e.value)},
      'entries': [for (final e in list.take(limit.clamp(1, 500))) _entry(e)],
      if (list.length > limit) 'more': list.length - limit,
    };
  }

  Map<String, Object?> _entry(Entry e) => {
    'id': e.id,
    'date': day(e.date),
    'amount': _m(e.amountCents),
    'kind': e.kind.name,
    'category': e.category,
    if (e.note.isNotEmpty) 'note': e.note,
    if (e.account.isNotEmpty) 'account': e.account,
    if (e.subscriptionId != null) 'fromRecurring': true,
    // Money between the person's own accounts: not income or spending, left out of the totals.
    if (isOwnTransfer(e)) 'betweenOwnAccounts': true,
    // Split with others, or paid back: only this much counts in the totals.
    if (countedCents(e) != e.amountCents) 'yourShare': _m(countedCents(e)),
  };

  Future<Map<String, Object?>> moneySummary(DateTime month) async {
    final now = clock();
    final next = DateTime(month.year, month.month + 1);
    final prev = DateTime(month.year, month.month - 1);
    await refreshOwnTransfers(db);
    final entries = await db.watchEntries(prev, next).first;
    final cur = MonthSummary(entries.where((e) => !e.date.isBefore(month) && !e.date.isAfter(now)).toList());
    final before = MonthSummary(entries.where((e) => e.date.isBefore(month)).toList());
    final budgets = await db.watchBudgets().first;
    final subs = (await db.watchSubscriptions().first).where((s) => s.active).toList();
    final ahead = subs.where((s) => s.nextDate.isAfter(now) && s.nextDate.isBefore(next)).toList();
    final target = int.tryParse((await db.readSettings())['wallet.target'] ?? '');
    final top = cur.byCategory.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    return {
      'month': DateFormat('MMMM y').format(month),
      'income': _m(cur.income),
      'spent': _m(cur.out),
      'net': _m(cur.net),
      if (cur.ownTransfers > 0) 'movedBetweenOwnAccounts': _m(cur.ownTransfers),
      'byCategory': {for (final e in top) e.key: _m(e.value)},
      'byKind': {for (final e in cur.byKind.entries) e.key.name: _m(e.value)},
      if (target != null && target > 0) 'monthlySpendingTarget': _m(target),
      'budgets': [
        for (final b in budgets)
          {'category': b.category, 'budget': _m(b.monthlyCents), 'spent': _m(cur.byCategory[b.category] ?? 0)},
      ],
      'recurringStillToCome': [
        for (final s in ahead)
          {'name': s.name, 'amount': _m(s.amountCents), 'date': day(s.nextDate), 'in': s.kind == EntryKind.income},
      ],
      'monthBefore': {'income': _m(before.income), 'spent': _m(before.out)},
    };
  }

  Future<Map<String, Object?>> recurring() async {
    final subs = await db.watchSubscriptions().first;
    var outMonthly = 0, inMonthly = 0;
    for (final s in subs.where((s) => s.active)) {
      if (s.kind == EntryKind.income) {
        inMonthly += monthlyCents(s);
      } else if (s.kind.sign < 0) {
        outMonthly += monthlyCents(s);
      }
    }
    return {
      'count': subs.length,
      'monthlyOut': _m(outMonthly),
      'monthlyIn': _m(inMonthly),
      'items': [
        for (final s in subs)
          {
            'id': s.id,
            'name': s.name,
            'amount': _m(s.amountCents),
            'type': s.kind == EntryKind.income
                ? 'income'
                : (s.kind == EntryKind.subscription ? 'payment' : s.kind.name),
            'category': s.category,
            'every': periodLabel(s.periodMonths),
            if (s.periodMonths != 1) 'perMonth': _m(monthlyCents(s)),
            'next': day(s.nextDate),
            if (s.account.isNotEmpty) 'account': s.account,
            if (!s.active) 'paused': true,
          },
      ],
    };
  }

  Future<Map<String, Object?>> accounts() async {
    final now = clock();
    final month = DateTime(now.year, now.month);
    final list = await db.watchAccounts().first;
    final out = <Map<String, Object?>>[];
    for (final a in list) {
      final entries = await db.watchAccountEntries(a.name).first;
      var balance = a.balanceCents, inM = 0, outM = 0;
      for (final e in entries) {
        final signed = e.kind.sign * e.amountCents;
        if (a.balanceAt != null && e.date.isAfter(a.balanceAt!) && !e.date.isAfter(now)) balance += signed;
        if (!e.date.isBefore(month) && !e.date.isAfter(now)) {
          if (signed > 0) inM += signed;
          if (signed < 0) outM -= signed;
        }
      }
      out.add({
        'name': a.name,
        if (a.balanceAt != null) 'balance': _m(balance) else 'balance': 'not set',
        if (a.balanceAt != null) 'balanceSetOn': day(a.balanceAt!),
        'thisMonthIn': _m(inM),
        'thisMonthOut': _m(outM),
      });
    }
    return {'accounts': out};
  }

  Future<Map<String, Object?>> savings() async {
    final goals = await db.watchGoals().first;
    final moves = await db.watchMoves().first;
    final now = clock();
    return {
      'goals': [
        for (final g in goals)
          if (!isPurchase(g))
            {
              'id': g.id,
              'name': g.name,
              'target': _m(g.targetCents),
              'saved': _m(savedFor(g.id, moves)),
              if (g.deadline != null) 'deadline': day(g.deadline!),
              if (g.archived) 'archived': true,
            },
      ],
      'purchaseGoals': [
        for (final g in sortPurchaseGoals(goals.where(isPurchase))) _purchaseGoal(g, planFor(g, moves, now: now)),
      ],
      'recentMoves': [
        for (final m in moves.take(15))
          {
            'goal': goals.where((g) => g.id == m.goalId).firstOrNull?.name,
            'amount': _m(m.amountCents),
            'date': day(m.date),
            if (m.note.isNotEmpty) 'note': m.note,
          },
      ],
    };
  }

  Map<String, Object?> _purchaseGoal(SavingsGoal g, PurchasePlan plan) {
    final pace = plan.pace;
    final status = g.archived
        ? 'bought'
        : plan.reached
        ? 'enough saved, ready to buy'
        : plan.overdue
        ? 'target date has passed'
        : pace == null
        ? null
        : switch (pace.state) {
            GoalState.reached => 'enough saved, ready to buy',
            GoalState.onTrack => 'on track',
            GoalState.ahead => '${_m(pace.gap)} ahead of plan',
            GoalState.behind => '${_m(-pace.gap)} behind plan',
          };
    return {
      'id': g.id,
      'name': g.name,
      'price': _m(g.targetCents),
      'putAside': _m(plan.saved),
      if (!g.archived) 'left': _m(plan.left),
      if (g.deadline != null) 'targetDate': day(g.deadline!),
      if (!g.archived && plan.perMonth != null) 'neededPerMonth': _m(plan.perMonth!),
      if (!g.archived && plan.perWeek != null) 'neededPerWeek': _m(plan.perWeek!),
      if (!g.archived && plan.projected != null) 'likelyReadyAtCurrentPace': day(plan.projected!),
      'status': ?status,
      if (g.archived && g.doneAt != null) 'boughtOn': day(g.doneAt!),
      if (g.link.isNotEmpty) 'link': g.link,
      if (g.note.isNotEmpty) 'notes': g.note,
    };
  }

  Future<Map<String, Object?>> investments() async {
    final list = await db.watchHoldings().first;
    var value = 0, invested = 0;
    final rows = <Map<String, Object?>>[];
    for (final h in list) {
      final v = (h.units * h.price * 100).round();
      value += v;
      invested += h.investedCents;
      rows.add({
        'name': h.name,
        if (h.symbol.isNotEmpty) 'symbol': h.symbol,
        'kind': h.kind,
        'units': h.units,
        'price': h.price,
        'value': _m(v),
        'invested': _m(h.investedCents),
        'gain': _m(v - h.investedCents),
        if (h.priceAt != null) 'priceOn': day(h.priceAt!),
        if (h.account.isNotEmpty) 'account': h.account,
      });
    }
    return {'value': _m(value), 'invested': _m(invested), 'gain': _m(value - invested), 'holdings': rows};
  }

  // Notes, habits, shopping

  /// Notes the model read to the end during this answer, with what they said ([AgentAction.noteMark]). Only those may
  /// have their text replaced; a note it saw half of would lose the rest.
  final _readNotes = <int, String>{};

  /// How much of a note comes along in a list, and at most when it is asked for by its id.
  static const noteChars = 1500, oneNoteChars = 40000;

  Future<Map<String, Object?>> notes({int? id, String? query, int limit = 15}) async {
    // A plain list is the Notes page; looking for something also finds archived notes, so they can be opened or edited.
    final q = query?.trim() ?? '';
    final list = id != null
        ? await (db.select(db.notes)..where((n) => n.id.equals(id))).get()
        : await db.watchNotes(query: q, archived: q.isEmpty ? false : null).first;
    final max = id == null ? noteChars : oneNoteChars;
    final shown = list.take(limit.clamp(1, 60)).toList();
    for (final n in shown) {
      if (n.body.length <= max) _readNotes[n.id] = AgentAction.noteMark(n.body);
    }
    return {
      'count': list.length,
      'notes': [
        for (final n in shown)
          {
            'id': n.id,
            if (n.title.isNotEmpty) 'title': n.title,
            // Line breaks and all: this text can come back as the whole note.
            'text': n.body.length > max ? '${n.body.substring(0, max)}…' : n.body,
            if (n.body.length > max) 'cut': true,
            if (n.pinned) 'pinned': true,
            if (n.archived) 'archived': true,
            'updated': day(n.updatedAt),
          },
      ],
    };
  }

  Future<Map<String, Object?>> habits({int days = 14}) async {
    final today = dateOnly(clock());
    final list = await db.watchHabits().first;
    final checks = await db.habitChecksSince(addDays(today, -400));
    const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return {
      'habits': [
        for (final h in list)
          () {
            final done = {for (final c in checks.where((c) => c.habitId == h.id)) c.day};
            final since = AppDatabase.dayKey(addDays(today, -days + 1));
            return {
              'id': h.id,
              'name': h.name,
              'on': h.days == '1111111' || h.days.length != 7
                  ? 'every day'
                  : [
                      for (var i = 0; i < 7; i++)
                        if (h.days[i] == '1') names[i],
                    ].join(', '),
              'streak': habitStreak(h, done, now: today),
              'doneToday': done.contains(AppDatabase.dayKey(today)),
              'dueToday': habitDueOn(h, today),
              'doneDays': (done.where((d) => d.compareTo(since) >= 0).toList()..sort()),
            };
          }(),
      ],
    };
  }

  Future<Map<String, Object?>> shopping() async {
    final list = await db.watchShopping().first;
    Map<String, Object?> one(ShoppingItem i) => {
      'name': i.name,
      if (i.quantity.isNotEmpty) 'quantity': i.quantity,
      if (i.store.isNotEmpty) 'store': i.store,
    };
    return {
      'toBuy': [for (final i in list.where((i) => !i.done)) one(i)],
      'bought': [for (final i in list.where((i) => i.done).take(30)) one(i)],
    };
  }

  // Spaces, work, applications

  Future<Map<String, Object?>> spaces() async {
    final today = dateOnly(clock());
    final list = await db.watchSpaces().first;
    final cals = {for (final c in await db.watchCalendars().first) c.id: c.name};
    final dated = access.reads('calendar'), tasked = access.reads('tasks');
    final ahead = dated && list.any((s) => s.calendarId != null)
        ? (await events(today, addDays(today, 90), limit: 400))['events'] as List
        : const [];
    final out = <Map<String, Object?>>[];
    for (final s in list) {
      final items = await db.watchSpaceItems(s.id).first;
      final todos = !tasked ? const <Todo>[] : (await db.watchSpaceTodos(s.id).first).where((t) => !t.done).toList();
      final calName = cals[s.calendarId];
      final dates = calName == null
          ? const []
          : ahead.where((e) => (e as Map)['calendar'] == calName).take(40).toList();
      out.add({
        'name': s.name,
        'type': switch (s.icon) {
          'school' => 'study',
          'work' => 'job',
          'science' => 'research',
          _ => s.icon,
        },
        'saved': [
          for (final i in items.take(30))
            {
              'kind': i.kind,
              if (i.title.isNotEmpty) 'title': i.title,
              if (i.body.trim().isNotEmpty) 'text': _clip(i.body, 400),
              if (i.kind == 'link' && i.url.isNotEmpty) 'url': i.url,
            },
        ],
        if (tasked)
          'openTasks': [
            for (final t in todos.take(40)) {'id': t.id, 'title': t.title, if (t.due != null) 'due': day(t.due!)},
          ],
        if (dated) 'upcomingDates': dates,
      });
    }
    return {
      'spaces': out,
      if (!dated || !tasked)
        'switchedOffForYou': [if (!dated) 'Calendar (calendar)', if (!tasked) 'Tasks and habits (tasks)'],
    };
  }

  Future<Map<String, Object?>> workLog(DateTime from, DateTime to) async {
    final days = (await db.watchWorkDays(from, to).first)..sort((a, b) => a.day.compareTo(b.day));
    final count = <String, int>{};
    var hours = 0.0;
    for (final d in days) {
      count[d.status] = (count[d.status] ?? 0) + 1;
      if (d.status == 'work' || d.status == 'remote') hours += d.hours ?? 0;
    }
    final schedule = WorkSchedule.parse((await db.readSettings())[WorkSchedule.key]);
    return {
      'from': day(from),
      'to': day(addDays(to, -1)),
      'contract': schedule.describe(),
      'totals': count,
      'hours': hours,
      'days': [
        for (final d in days)
          {
            'day': d.day,
            'status': d.status,
            if (d.hours != null) 'hours': d.hours,
            if (d.note.isNotEmpty) 'note': d.note,
          },
      ],
    };
  }

  Future<Map<String, Object?>> applications() async {
    final list = await db.watchApplications().first;
    return {
      'applications': [
        for (final a in list)
          {
            'company': a.company,
            if (a.role.isNotEmpty) 'role': a.role,
            'status': a.status,
            if (a.deadline != null) 'deadline': day(a.deadline!),
            if (a.appliedAt != null) 'applied': day(a.appliedAt!),
            if (a.location.isNotEmpty) 'location': a.location,
            if (a.notes.trim().isNotEmpty) 'notes': _clip(a.notes, 200),
          },
      ],
    };
  }

  // Apps Ember made

  Future<Map<String, Object?>> apps() async => {
    'apps': [
      for (final a in await db.watchMadeApps().first)
        {
          'id': a.uid,
          'name': a.name,
          if (a.description.isNotEmpty) 'about': a.description,
          if (!a.built) 'state': (MadeBuilds.instance.job(a.uid)?.running ?? false) ? 'being built' : 'not finished',
          'lists': {
            for (final MapEntry(:key, :value) in madeLists(await db.madeValues(a.uid)).entries)
              key: {
                'records': value.length,
                'example': {
                  for (final f in value.last.entries)
                    if (f.key != 'id' && f.key != 'createdAt')
                      f.key: f.value is String ? _clip('${f.value}', 60) : f.value,
                },
              },
          },
        },
    ],
  };

  Future<Map<String, Object?>> appData(String app, {String? list, int limit = 50}) async {
    final all = await db.watchMadeApps().first, want = app.toLowerCase();
    final a =
        all.where((a) => a.uid == app || a.name.toLowerCase() == want).firstOrNull ??
        all.where((a) => want.isNotEmpty && a.name.toLowerCase().contains(want)).firstOrNull;
    if (a == null) return {'error': 'No app has that name. Read get_apps for the names.'};
    final data = await db.madeValues(a.uid);
    final lists = madeLists(data);
    if (list == null) {
      return {
        'app': a.name,
        'lists': {for (final l in lists.entries) l.key: l.value.length},
        'values': {
          for (final v in data.entries)
            if (!v.key.contains('/')) v.key: v.value is String ? _clip('${v.value}', 500) : v.value,
        },
      };
    }
    final rows = lists[list];
    if (rows == null) return {'error': 'That list does not exist. Its lists: ${lists.keys.join(', ')}.'};
    return {'app': a.name, 'list': list, 'total': rows.length, 'records': rows.reversed.take(limit).toList()};
  }

  // Weather

  Future<Map<String, Object?>> weatherFor(String? city) async {
    final cities = await db.watchCities().first;
    if (cities.isEmpty) return {'error': 'No cities saved in Weather.'};
    final c = cities.firstWhere(
      (c) => city != null && c.name.toLowerCase().contains(city.toLowerCase()),
      orElse: () => cities.first,
    );
    final lookup = weather ?? (c) => WeatherService.instance.forecast(c.latitude, c.longitude);
    final Forecast f;
    try {
      f = await lookup(c).timeout(const Duration(seconds: 12));
    } catch (_) {
      return {'city': c.name, 'error': 'The forecast could not be loaded right now.'};
    }
    return {
      'city': c.name,
      'savedCities': [for (final x in cities) x.name],
      'now': {
        'temperatureC': f.temperature.round(),
        'feelsLikeC': f.feelsLike.round(),
        'sky': WeatherCode.label(f.code),
        'windKmh': f.wind.round(),
        'humidity': f.humidity,
      },
      'days': [
        for (final d in f.days.take(7))
          {
            'date': day(d.date),
            'sky': WeatherCode.label(d.code),
            'minC': d.min.round(),
            'maxC': d.max.round(),
            'rainChance': d.rainChance,
          },
      ],
    };
  }

  // Search

  Future<Map<String, Object?>> search(String query) async {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return {'error': 'Give something to search for.'};
    final today = dateOnly(clock());
    bool hit(String s) => s.toLowerCase().contains(q);
    final inNotes = access.reads('notes'), inTasks = access.reads('tasks'), inEvents = access.reads('calendar');
    final inMoney = access.reads('money'), inShopping = access.reads('shopping'), inSpaces = access.reads('spaces');
    const nothing = <String, Object?>{'events': <Object?>[]};
    final notesHit = !inNotes
        ? const <Note>[]
        : (await db.watchNotes(query: query.trim(), archived: null).first).take(10);
    final todos = !inTasks
        ? const <Todo>[]
        : (await db.watchTodos().first).where((t) => hit('${t.title} ${t.details}')).take(20);
    // What is still to come first: a weekly lecture would fill any list with its past dates.
    final ahead = !inEvents ? nothing : await events(today, addDays(today, 366), query: q, limit: 20);
    final all = !inEvents
        ? const []
        : (await events(addDays(today, -365), today, query: q, limit: 100000))['events']! as List;
    final going = {for (final e in ahead['events']! as List) '${e['id']} ${e['date'] ?? e['start']}'};
    final past = [
      for (final e in all.reversed)
        if (!going.contains('${e['id']} ${e['date'] ?? e['start']}')) e,
    ];
    final entries = !inMoney
        ? const <Entry>[]
        : (await db.watchEntries(addDays(today, -730), addDays(today, 1)).first)
              .where((e) => hit('${e.note} ${e.category} ${e.account}'))
              .toList();
    final subs = !inMoney
        ? const <Subscription>[]
        : (await db.watchSubscriptions().first).where((s) => hit('${s.name} ${s.category}'));
    final shop = !inShopping ? const <ShoppingItem>[] : (await db.watchShopping().first).where((i) => hit(i.name));
    final spaceItems = !inSpaces
        ? const <SpaceItem>[]
        : (await (db.select(db.spaceItems)..orderBy([(i) => OrderingTerm.desc(i.updatedAt)])).get())
              .where((i) => hit('${i.title} ${i.body} ${i.url}'))
              .take(10);
    return {
      if (inNotes)
        'notes': [
          for (final n in notesHit)
            {
              'id': n.id,
              if (n.title.isNotEmpty) 'title': n.title,
              'text': _clip(n.body, 300),
              if (n.archived) 'archived': true,
            },
        ],
      if (inTasks)
        'tasks': [
          for (final t in todos)
            {'id': t.id, 'title': t.title, 'due': t.due == null ? null : day(t.due!), 'done': t.done},
        ],
      if (inEvents) 'events': ahead['events'],
      'moreEvents': ?ahead['more'],
      if (past.isNotEmpty) 'pastEvents': past.take(10).toList(),
      if (past.length > 10) 'morePastEvents': past.length - 10,
      if (inMoney)
        'entries': {
          'count': entries.length,
          'total': _m(MonthSummary(entries).out),
          'latest': [for (final e in entries.take(15)) _entry(e)],
        },
      if (inMoney)
        'recurring': [
          for (final s in subs) {'id': s.id, 'name': s.name, 'amount': _m(s.amountCents), 'next': day(s.nextDate)},
        ],
      if (inShopping)
        'shopping': [
          for (final i in shop) {'name': i.name, 'bought': i.done},
        ],
      if (inSpaces)
        'spaceItems': [
          for (final i in spaceItems) {'title': i.title, if (i.body.isNotEmpty) 'text': _clip(i.body, 200)},
        ],
      ..._leftOut('search_hub'),
    };
  }

  static String _clip(String s, int n) {
    final t = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return t.length > n ? '${t.substring(0, n)}…' : t;
  }

  /// Everything a model without tools needs in one block: the next two weeks, all recurring money, this
  /// month's spending, open tasks, notes, habits, shopping, spaces and more. Used for Claude Code, the
  /// Claude app and models that cannot call tools.
  ///
  /// At most [maxChars]: the parts come in order of use, and one that does not fit is left out by name, so a full
  /// Ember still gets an answer.
  ///
  /// Only the parts the owner lets the AI read. The latest emails come along, by sender and subject, only when the
  /// [question] is about mail.
  Future<String> snapshot({int maxChars = 70000, String question = ''}) async {
    final today = dateOnly(clock());
    final parts = <String, Future<Object?>>{
      if (access.reads('calendar'))
        'Calendar, today and the next 14 days': events(today, addDays(today, 15), limit: 120),
      if (access.reads('tasks')) 'Open tasks': tasks(),
      if (access.reads('money')) ...{
        'Recurring payments and income': recurring(),
        'Accounts': accounts(),
        'This month\'s money': moneySummary(DateTime(today.year, today.month)),
        'Latest wallet entries': transactions(addDays(today, -45), addDays(today, 1), limit: 30),
        'Savings': savings(),
        'Investments': investments(),
      },
      if (access.reads('notes')) 'Recent notes': notes(limit: 10),
      if (access.reads('tasks')) 'Habits': habits(days: 7),
      if (access.reads('shopping')) 'Shopping list': shopping(),
      if (access.reads('spaces')) ...{
        'Spaces': spaces(),
        'Work log this month': workLog(DateTime(today.year, today.month), DateTime(today.year, today.month + 1)),
        'Applications': applications(),
      },
      if (access.reads('apps')) 'Apps Ember made for the user': apps(),
      if (mail != null && access.reads('mail') && MailForAi.asksAbout(question))
        'Latest emails, without their text': mail!.list(limit: 20),
    };
    final out = StringBuffer();
    final left = <String>[], failed = <String>[];
    // They all run at once; one that fails before its turn below must not count as an error nobody caught.
    for (final f in parts.values) {
      f.ignore();
    }
    for (final e in parts.entries) {
      try {
        final text = '## ${e.key}\n${jsonEncode(await e.value)}';
        if (out.length + text.length > maxChars) {
          left.add(e.key);
        } else {
          out.writeln(text);
        }
      } catch (_) {
        failed.add(e.key);
      }
    }
    if (left.isNotEmpty) {
      out.writeln('## Left out because there is too much of it (say so when asked about it)\n${left.join(', ')}');
    }
    if (failed.isNotEmpty) {
      out.writeln(
        '## Could not be read just now (say so when asked, never that there is nothing)\n${failed.join(', ')}',
      );
    }
    final cities = !access.reads('weather') ? const <City>[] : await db.watchCities().first;
    if (cities.isNotEmpty) {
      final f = WeatherService.instance.cached(cities.first.latitude, cities.first.longitude);
      if (f != null) {
        out.writeln(
          '## Weather in ${cities.first.name}\nNow ${f.temperature.round()}°C, ${WeatherCode.label(f.code)}. '
          '${f.days.take(3).map((d) => '${day(d.date)}: ${d.min.round()} to ${d.max.round()}°C, ${WeatherCode.label(d.code)}, rain ${d.rainChance}%').join('; ')}.',
        );
      }
    }
    return out.toString().trim();
  }
}
