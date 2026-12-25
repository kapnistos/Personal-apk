import 'package:flutter/material.dart';

import '../core/edition.dart';
import '../core/mini_app.dart';
import '../core/settings.dart' show aiFeaturesOn;
import '../core/theme.dart';
import 'airpods/airpods_link.dart';
import 'airpods/airpods_page.dart';
import 'calendar/calendar_page.dart';
import 'claude/claude_page.dart';
import 'clock/clock_page.dart';
import 'convert/convert_page.dart';
import 'habits/habits_page.dart';
import 'internships/internships_page.dart';
import 'lists/lists_page.dart';
import 'mail/mail_page.dart';
import 'news/news_page.dart';
import 'research/research_page.dart';
import 'shopping/shopping_model.dart';
import 'spaces/my_spaces.dart';
import 'spaces/space_page.dart';
import 'wallet/wallet_page.dart';
import 'weather/weather_page.dart';

/// Every mini-app on the home screen, in display order.
List<MiniApp> get miniApps => _allApps
    .where((a) => personalEdition || !personalOnlyApps.contains(a.id) || (a.id == 'internships' && hasInternshipData))
    .where((a) => aiFeaturesOn || a.id != 'claude')
    // Only Android can open the AirPods control channel.
    .where((a) => !hasAirPods || a.id != 'airpods' || AirPodsController.instance.supported)
    .toList();

final _allApps = <MiniApp>[
  MiniApp(
    id: 'weather',
    title: 'Weather',
    subtitle: 'Forecast and rain radar',
    icon: Icons.wb_sunny_rounded,
    color: TileColors.weather,
    builder: (_) => const WeatherPage(),
  ),
  MiniApp(
    id: 'calendar',
    title: 'Calendar',
    subtitle: 'Events and reminders',
    icon: Icons.calendar_month_rounded,
    color: const Color(0xFF2D8C9E),
    builder: (_) => const CalendarPage(),
  ),
  MiniApp(
    id: 'clock',
    title: 'Clock',
    subtitle: 'Alarms, timer and stopwatch',
    icon: Icons.alarm_rounded,
    color: clockColor,
    builder: (_) => const ClockPage(),
  ),
  MiniApp(
    id: 'todo',
    title: 'Lists',
    subtitle: 'To-do, notes and shopping',
    icon: Icons.check_circle_rounded,
    color: TileColors.todo,
    builder: (_) => const ListsPage(),
  ),
  MiniApp(
    id: 'wallet',
    title: 'Wallet',
    subtitle: 'Spending, subscriptions, taxes',
    icon: Icons.account_balance_wallet_rounded,
    color: TileColors.finance,
    builder: (_) => const WalletPage(),
  ),
  MiniApp(
    id: 'shopping',
    title: 'Shopping',
    subtitle: 'One list, sorted by the cheapest shop',
    icon: Icons.shopping_basket_rounded,
    color: shoppingColor,
    builder: (_) => const ListsPage(initial: ListsView.shopping),
  ),
  MiniApp(
    id: 'habits',
    title: 'Habits',
    subtitle: 'Daily habits and streaks',
    icon: Icons.local_fire_department_rounded,
    color: habitColor,
    builder: (_) => const HabitsPage(),
  ),
  MiniApp(
    id: 'job',
    title: 'Job',
    subtitle: 'Shifts, work days and days off',
    icon: Icons.work_rounded,
    color: const Color(0xFF1F7A5A),
    builder: (_) => const SpaceLauncher(gid: 'seed-job', fallbackName: 'Job'),
  ),
  MiniApp(
    id: 'lab',
    title: 'Lab',
    subtitle: 'Research plan, meetings, papers',
    icon: Icons.science_rounded,
    color: const Color(0xFF7A5BC0),
    builder: (_) => const SpaceLauncher(gid: 'seed-lab', fallbackName: 'Lab research'),
  ),
  MiniApp(
    id: 'research',
    title: 'Research',
    subtitle: 'Plan, tests, papers, discussions',
    icon: Icons.biotech_rounded,
    color: const Color(0xFF8B6A2E),
    builder: (_) => const ResearchPage(),
  ),
  MiniApp(
    id: 'uni',
    title: 'University',
    subtitle: 'Exams, lectures, study plan',
    icon: Icons.school_rounded,
    color: const Color(0xFFC0563F),
    builder: (_) => const SpaceLauncher(gid: 'seed-uni', fallbackName: 'University'),
  ),
  MiniApp(
    id: 'spaces',
    title: 'Spaces',
    subtitle: 'Make your own sections',
    icon: Icons.dashboard_customize_rounded,
    color: const Color(0xFF5F6B7A),
    builder: (_) => const SpacesPage(),
  ),
  MiniApp(
    id: 'internships',
    title: 'Internships',
    subtitle: 'Where to apply and by when',
    icon: Icons.badge_rounded,
    color: internshipColor,
    builder: (_) => const InternshipsPage(),
  ),
  MiniApp(
    id: 'convert',
    title: 'Convert',
    subtitle: 'Currency and units, works offline',
    icon: Icons.currency_exchange_rounded,
    color: convertColor,
    builder: (_) => const ConvertPage(),
  ),
  MiniApp(
    id: 'news',
    title: 'News',
    subtitle: 'What you should know today',
    icon: Icons.newspaper_rounded,
    color: const Color(0xFF8A5A44),
    builder: (_) => const NewsPage(),
  ),
  MiniApp(
    id: 'mail',
    title: 'Mail',
    subtitle: 'Gmail, Proton and IMAP',
    icon: Icons.mail_rounded,
    color: TileColors.mail,
    builder: (_) => const MailPage(),
  ),
  if (hasAirPods)
    MiniApp(
      id: 'airpods',
      title: 'AirPods',
      subtitle: 'Battery, noise control, ear detection',
      icon: Icons.headphones_rounded,
      color: airPodsColor,
      builder: (_) => const AirPodsPage(),
    ),
  MiniApp(
    id: 'claude',
    title: 'Claude',
    subtitle: 'Ask on your plan',
    icon: Icons.chat_bubble_rounded,
    color: TileColors.claude,
    builder: (_) => const ClaudePage(),
  ),
];
