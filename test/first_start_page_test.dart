// The first start as someone goes through it, Help, and what empty pages offer.
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/lists/lists_page.dart';
import 'package:hub/apps/news/news_page.dart';
import 'package:hub/apps/news/news_service.dart';
import 'package:hub/apps/spaces/my_spaces.dart';
import 'package:hub/apps/spaces/space_page.dart';
import 'package:hub/apps/wallet/wallet_page.dart';
import 'package:hub/apps/weather/weather_service.dart';
import 'package:hub/core/brand.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/first_start.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/main.dart';
import 'package:hub/shell/automations_page.dart' show BackupPage;
import 'package:hub/shell/first_start_page.dart';
import 'package:hub/shell/help_page.dart';
import 'package:hub/shell/menu_layout.dart';
import 'package:hub/shell/settings_page.dart';
import 'package:hub/shell/shell.dart';

import '../screenshots/screenshots_test.dart' show loadFonts;

void main() {
  setUpAll(loadFonts);
  late AppDatabase db;
  late AppSettings settings;
  final lyon = Place(name: 'Lyon', region: 'France', latitude: 45.75, longitude: 4.85, country: 'FR');

  setUp(() {
    AppDatabase.oldStarterRows = false;
    deviceZone = () async => 'Europe/Paris';
    findPlaces = (name) async => [if (name == 'Paris' || name == 'Lyon') lyon];
    NewsService.instance
      ..items = []
      ..fetchedAt = DateTime.now();
  });
  tearDown(() => AppDatabase.oldStarterRows = true);

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 120));
    }
  }

  Future<void> start(WidgetTester t, {Size size = const Size(390, 844), bool firstStart = true, Widget? page}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    db = AppDatabase(NativeDatabase.memory());
    settings = AppSettings(db);
    await t.runAsync(() async {
      await settings.load();
      if (page != null) await finishFirstStart(db, settings, StartChoices(), const Region(country: 'FR'));
    });
    await t.pumpWidget(
      page == null
          ? HubApp(db: db, settings: settings, firstStart: firstStart)
          : Hub(
              db: db,
              settings: settings,
              child: MaterialApp(
                theme: buildTheme(Brightness.light),
                localizationsDelegates: GlobalMaterialLocalizations.delegates,
                home: page,
              ),
            ),
    );
    await settle(t);
  }

  Future<void> stop(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 15));
    await t.runAsync(db.close);
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pump();
    await t.tap(f);
    await settle(t);
  }

  testWidgets('everyone else opens on Home', (t) async {
    await start(t, firstStart: false);
    expect(find.byType(Shell), findsOneWidget);
    expect(find.byType(FirstStart), findsNothing);
    await stop(t);
  });

  testWidgets('from the welcome to Home, with what was chosen', (t) async {
    // Everything Android would be asked goes over a channel.
    final asked = <String>[];
    t.binding.defaultBinaryMessenger.allMessagesHandler = (channel, handler, message) {
      asked.add(channel);
      return handler?.call(message);
    };
    addTearDown(() => t.binding.defaultBinaryMessenger.allMessagesHandler = null);
    await start(t);
    expect(find.text('Welcome to $appName'), findsOneWidget);
    await tap(t, find.text('Get started'));
    await t.enterText(find.byType(TextField), 'Alex');
    await tap(t, find.text('Continue'));
    await tap(t, find.text('Follow my money'));
    await tap(t, find.text('Build habits'));
    await tap(t, find.text('Continue'));
    expect(find.text('EUR'), findsOneWidget);
    expect(find.text('Lyon, France'), findsOneWidget, reason: 'the town of the time zone is filled in');
    await tap(t, find.text('°F'));
    await tap(t, find.text('Continue'));
    await tap(t, find.byType(SwitchListTile));
    await tap(t, find.text('Open $appName'));
    expect(find.byType(Shell), findsOneWidget);
    expect(find.text('Welcome to $appName'), findsNothing);
    expect(settings.name, 'Alex');
    expect(settings.tempUnit, TempUnit.fahrenheit);
    expect(settings.aiEnabled, isFalse);
    expect(barIds(settings), ['wallet', 'app:habits', 'apps']);
    expect(settings.raw(firstStartKey), 'done');
    expect(find.text('Add your first event or task'), findsOneWidget);
    expect(asked.where((c) => RegExp('permission|geolocator|notification|calendar|bluetooth').hasMatch(c)), isEmpty);
    await stop(t);
  });

  testWidgets('every page can be skipped, and skipping forgets what was filled in', (t) async {
    await start(t);
    await tap(t, find.text('Get started'));
    await t.enterText(find.byType(TextField), 'Alex');
    for (var i = 0; i < 4; i++) {
      expect(find.byType(Shell), findsNothing);
      await tap(t, find.text('Skip'));
    }
    expect(find.byType(Shell), findsOneWidget);
    expect(settings.name, '');
    expect(settings.currency, 'EUR');
    expect(settings.raw(aiEnabledKey), isNull);
    await t.runAsync(() async => expect(await db.watchCities().first, isEmpty));
    await stop(t);
  });

  testWidgets('Back goes a page back, by its button and by that of the phone, and keeps what was filled in', (t) async {
    await start(t);
    await tap(t, find.text('Get started'));
    await t.enterText(find.byType(TextField), 'Alex');
    await tap(t, find.text('Continue'));
    await tap(t, find.text('Study'));
    await tap(t, find.byTooltip('Back'));
    expect(find.text('Alex'), findsOneWidget);
    await t.binding.handlePopRoute();
    await settle(t);
    expect(find.text('Welcome to $appName'), findsOneWidget);
    await tap(t, find.text('Get started'));
    await tap(t, find.text('Continue'));
    expect(t.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, 'Study')).value, isTrue);
    await stop(t);
  });

  testWidgets('without a connection it still goes on, and another town can be picked', (t) async {
    findPlaces = (name) async => name == 'Lyon' ? [lyon] : throw WeatherException('No connection.');
    await start(t);
    await tap(t, find.text('Get started'));
    await tap(t, find.text('Skip'));
    await tap(t, find.text('Skip'));
    expect(find.text('No city yet. Tap to choose one.'), findsOneWidget);
    await tap(t, find.text('Weather for'));
    await t.enterText(find.byType(TextField), 'Nowhere');
    await t.pump(const Duration(milliseconds: 400));
    await settle(t);
    expect(find.text('No connection.'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'Lyon');
    await t.pump(const Duration(milliseconds: 400));
    await settle(t);
    await tap(t, find.text('France'));
    expect(find.text('Lyon, France'), findsOneWidget);
    await tap(t, find.text('Currency'));
    await tap(t, find.text('GBP'));
    await tap(t, find.text('Continue'));
    await tap(t, find.text('Skip'));
    expect(settings.currency, 'GBP');
    await t.runAsync(() async => expect((await db.watchCities().first).single.name, 'Lyon'));
    await stop(t);
  });

  testWidgets('"I already use" leads to a backup, and goes on once data came in', (t) async {
    await start(t);
    await tap(t, find.text('I already use $appName'));
    await tap(t, find.text('Restore a backup'));
    expect(find.byType(BackupPage), findsOneWidget);
    await t.binding.handlePopRoute();
    await settle(t);
    expect(find.textContaining('Nothing came in yet'), findsOneWidget);
    await tap(t, find.text('Restore a backup'));
    await t.runAsync(
      () => db.customStatement("INSERT INTO notes (title, body, created_at, updated_at) VALUES ('a','b',1,1)"),
    );
    await t.binding.handlePopRoute();
    await settle(t);
    expect(find.byType(Shell), findsOneWidget);
    expect(settings.raw(firstStartKey), 'done');
    expect(settings.raw(startCountryKey), isNull);
    await stop(t);
  });

  testWidgets('"I already use" leads to the computer, and goes on once connected', (t) async {
    await start(t);
    await tap(t, find.text('I already use $appName'));
    await tap(t, find.text('Connect to your computer'));
    expect(find.byType(SyncPage), findsOneWidget);
    settings.syncMode = 'client';
    await t.binding.handlePopRoute();
    await settle(t);
    expect(find.byType(Shell), findsOneWidget);
    settings.syncMode = 'off';
    await stop(t);
  });

  for (final dark in [false, true]) {
    testWidgets('fits the smallest phone at the largest text, with less motion, ${dark ? 'dark' : 'light'}', (t) async {
      t.platformDispatcher.textScaleFactorTestValue = 2;
      t.platformDispatcher.platformBrightnessTestValue = dark ? Brightness.dark : Brightness.light;
      t.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(t.platformDispatcher.clearAllTestValues);
      await start(t, size: const Size(320, 568));
      for (final title in [
        'Welcome to $appName',
        'What should $appName call you?',
        'What do you want to use it for?',
        'Money and weather',
        'Your data stays with you',
      ]) {
        expect(t.takeException(), isNull, reason: title);
        final f = find.text(title);
        expect(f, findsOneWidget);
        expect(Theme.of(t.element(f)).brightness, dark ? Brightness.dark : Brightness.light);
        // The button is on screen without scrolling.
        expect(t.getRect(find.byType(FilledButton)).bottom, lessThanOrEqualTo(568));
        await tap(t, find.byType(FilledButton));
      }
      expect(t.takeException(), isNull);
      expect(find.byType(Shell), findsOneWidget);
      await stop(t);
    });
  }

  group('Help', () {
    testWidgets('is in Settings and leads to the backup', (t) async {
      await start(t, page: const SettingsPage());
      await t.scrollUntilVisible(find.text('Help'), 200, scrollable: find.byType(Scrollable).first);
      await tap(t, find.text('Help'));
      expect(find.byType(HelpPage), findsOneWidget);
      await tap(t, find.text('Back up'));
      expect(find.byType(BackupPage), findsOneWidget);
      await stop(t);
    });

    testWidgets('shows a contact only when there is one, and says nothing of the chat with AI off', (t) async {
      await start(t, page: const HelpPage(contact: ''));
      expect(find.text('Get in touch', skipOffstage: false), findsNothing);
      expect(find.text('The chat', skipOffstage: false), findsOneWidget);
      await t.runAsync(() => settings.setRaw(aiEnabledKey, 'off'));
      await settle(t);
      expect(find.text('The chat', skipOffstage: false), findsNothing);
      await stop(t);
      await start(
        t,
        size: const Size(390, 2400),
        page: const HelpPage(contact: 'help@example.com'),
      );
      expect(find.text('help@example.com'), findsOneWidget);
      await stop(t);
    });

    for (final dark in [false, true]) {
      testWidgets('fits the smallest phone at the largest text ${dark ? 'dark' : 'light'}', (t) async {
        t.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(t.platformDispatcher.clearAllTestValues);
        await start(
          t,
          size: const Size(320, 568),
          page: Theme(
            data: buildTheme(dark ? Brightness.dark : Brightness.light),
            child: const HelpPage(contact: 'help@example.com'),
          ),
        );
        for (var i = 0; i < 12; i++) {
          await t.drag(find.byType(ListView), const Offset(0, -400));
          await t.pump();
        }
        expect(t.takeException(), isNull);
        await stop(t);
      });
    }
  });

  group('an empty page offers a next step', () {
    for (final (name, page, button) in <(String, Widget, String)>[
      ('Wallet', const WalletPage(), 'Add an expense'),
      ('News', const NewsPage(), 'Load the news'),
      ('Spaces', const SpacesPage(), 'Make a space'),
      ('Shopping', const ListsPage(initial: ListsView.shopping), 'Add something'),
    ]) {
      testWidgets(name, (t) async {
        await start(t, size: const Size(390, 1400), page: page);
        expect(find.widgetWithText(OutlinedButton, button), findsOneWidget);
        await stop(t);
      });
    }

    testWidgets('Job is set up with one tap', (t) async {
      await start(
        t,
        page: const SpaceLauncher(gid: 'seed-job', fallbackName: 'Job'),
      );
      await tap(t, find.text('Set up Job'));
      expect(find.byType(SpacePage), findsOneWidget);
      await stop(t);
    });

    testWidgets('no shops are named where Ember knows none', (t) async {
      await start(t, page: const ListsPage(initial: ListsView.shopping));
      expect(find.text('By shop'), findsNothing);
      expect(find.byTooltip('Which shop for what'), findsNothing);
      await stop(t);
    });
  });

  test('no name or address of a person in the app or its tests', () {
    // Built from parts, so this file does not hold it either. The address of the repo is not a name in a text.
    final name = RegExp('\\b(${['Geor', 'gios'].join()}|${['Kapni', 'stos'].join()})\\b', caseSensitive: false);
    final found = [
      for (final dir in ['lib', 'test', 'screenshots'])
        for (final f in Directory(dir).listSync(recursive: true).whereType<File>())
          if (f.path.endsWith('.dart'))
            for (final line in f.readAsStringSync().split('\n'))
              if (name.hasMatch(
                line.replaceAll(RegExp(r'(github\.com/\w+|\w+\.github\.io)/', caseSensitive: false), ''),
              ))
                '${f.path}: ${line.trim()}',
    ];
    expect(found, isEmpty);
  });
}
