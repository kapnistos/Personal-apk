// Who sees the first start and who never does, what it saves, and what a new install begins with.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/news/news_service.dart';
import 'package:hub/apps/shopping/shopping_model.dart';
import 'package:hub/apps/weather/weather_service.dart';
import 'package:hub/core/backup.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/first_start.dart';
import 'package:hub/core/reminders.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/sync/sync_engine.dart';
import 'package:hub/main.dart' show askWhenReminded;
import 'package:hub/shell/menu_layout.dart';

import 'sync_test.dart' show roundTrip, tick;

class _Plugin implements FlutterLocalNotificationsPlugin {
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

void main() {
  final open = <AppDatabase>[];

  setUp(() => AppDatabase.oldStarterRows = false);
  tearDown(() async {
    for (final db in open) {
      await db.close();
    }
    open.clear();
    AppDatabase.oldStarterRows = true;
  });

  Future<(AppDatabase, AppSettings)> make({bool old = false}) async {
    AppDatabase.oldStarterRows = old;
    final db = AppDatabase(NativeDatabase.memory());
    open.add(db);
    final s = AppSettings(db);
    await s.load();
    AppDatabase.oldStarterRows = false;
    return (db, s);
  }

  /// The app opened again on the same database.
  Future<AppSettings> again(AppDatabase db) async {
    final s = AppSettings(db);
    await s.load();
    return s;
  }

  group('who sees it', () {
    test('a new install does, also when it was closed halfway, until it is finished', () async {
      final (db, s) = await make();
      expect(await needsFirstStart(db, s), isTrue);
      expect(await needsFirstStart(db, await again(db)), isTrue);
      await finishFirstStart(db, s, StartChoices(), const Region());
      expect(await needsFirstStart(db, await again(db)), isFalse);
    });

    test('a new install as it really is, with the mark that keeps the AI out until the owner chose', () async {
      AppDatabase.marksNewInstall = true;
      addTearDown(() => AppDatabase.marksNewInstall = false);
      final (db, s) = await make();
      expect(await db.readSettings(), hasLength(1));
      expect(await needsFirstStart(db, s), isTrue);
      expect(await needsFirstStart(db, await again(db)), isTrue);
      await finishFirstStart(db, s, StartChoices(), const Region());
      expect(await needsFirstStart(db, await again(db)), isFalse);
    });

    test('not after everything was deleted again', () async {
      final (db, s) = await make();
      await needsFirstStart(db, s);
      await finishFirstStart(db, s, StartChoices(), const Region());
      expect(await isUntouched(db), isTrue);
      expect(await needsFirstStart(db, await again(db)), isFalse);
    });

    test('an install from before does not, even one that never wrote a setting or a row', () async {
      final (db, s) = await make(old: true);
      expect(await db.readSettings(), isEmpty);
      expect(await needsFirstStart(db, s), isFalse);
      expect(s.raw(firstStartKey), isNull, reason: 'nothing changes for them');
    });

    test('an install from before whose owner deleted everything does not', () async {
      final (db, s) = await make();
      await s.setRaw('asked-notifications', '1');
      expect(await isUntouched(db), isTrue);
      expect(await needsFirstStart(db, await again(db)), isFalse);
      expect(await db.readSettings(), {'asked-notifications': '1'});
    });

    for (final v in [4, 5, 6]) {
      test('an update from database version $v does not', () async {
        final dir = Directory.systemTemp.createTempSync('ember-first');
        addTearDown(() => dir.deleteSync(recursive: true));
        final file = File('${dir.path}/hub.db');
        File('test/fixtures/v$v.db').copySync(file.path);
        final db = AppDatabase(NativeDatabase(file));
        final s = await again(db);
        expect(await needsFirstStart(db, s), isFalse);
        expect(s.raw(firstStartKey), isNull);
        await db.close();
      });
    }

    for (final replace in [true, false]) {
      test('a backup restored on a new phone ends it (${replace ? 'replace' : 'merge'})', () async {
        final (old, oldS) = await make(old: true);
        await oldS.setName('Alex');
        await oldS.setRaw('asked-notifications', '1');
        await old.addTodo('Call the bank');
        final json = await backupJson(old);

        final (db, s) = await make();
        expect(await needsFirstStart(db, s), isTrue);
        replace ? await restoreBackup(db, json, replace: true) : await mergeBackup(db, json);
        // Closed right after, before the app could say it was finished.
        final next = await again(db);
        expect(await needsFirstStart(db, next), isFalse);
        expect(next.raw(firstStartKey), 'done');
        expect(next.raw(startCountryKey), isNull, reason: 'what depended on the owner stays as it was');
        expect(cheapestMap(next), defaultCheapest);
      });
    }

    test('a second device that joined a computer does not, before and after the first sync', () async {
      final (server, _) = await make(old: true);
      await server.addTodo('Call the bank');
      final (db, s) = await make();
      expect(await needsFirstStart(db, s), isTrue);
      await db.writeSetting('syncMode', 'client');
      expect(await needsFirstStart(db, await again(db)), isFalse);

      final a = SyncEngine(db), b = SyncEngine(server);
      await b.setRole('server');
      await a.setRole('client');
      await tick();
      await roundTrip(a, b);
      expect((await db.watchTodos().first).single.title, 'Call the bank');
      await db.writeSetting('syncMode', 'off');
      expect(await needsFirstStart(db, await again(db)), isFalse);
      // And the empty device took nothing away on the computer.
      expect((await server.watchAccounts().first).length, 3);
      expect((await server.watchSpaces().first).map((x) => x.name), ['Job', 'University']);
      expect((await server.watchCities().first).single.name, 'Amsterdam');
    });

    test('when the database cannot be read the answer is no', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final s = await again(db);
      await db.close();
      expect(await needsFirstStart(db, s), isFalse);
    });
  });

  group('what a new install begins with', () {
    test('one calendar and nothing of anyone', () async {
      final (db, _) = await make();
      expect((await db.watchCalendars().first).map((c) => c.name), ['Personal']);
      expect(await db.watchAccounts().first, isEmpty);
      expect(await db.watchCities().first, isEmpty);
      expect(await db.watchSpaces().first, isEmpty);
      expect(await isUntouched(db), isTrue);
    });

    test('skipping everything takes currency and degrees from the device', () async {
      final (db, s) = await make();
      await finishFirstStart(db, s, StartChoices(), Region.of(zone: 'America/Chicago', locale: 'US'));
      expect(s.currency, 'USD');
      expect(s.tempUnit, TempUnit.fahrenheit);
      expect(s.name, '');
      expect(s.raw(aiEnabledKey), isNull);
      expect(barIds(s), ['calendar', 'todo', 'wallet', 'apps']);
      expect(await db.watchCities().first, isEmpty);
      expect(await db.watchSpaces().first, isEmpty);
    });

    test('what was chosen is there', () async {
      final (db, s) = await make();
      final c = StartChoices()
        ..name = ' Alex '
        ..uses = {StartUse.study, StartUse.money}
        ..currency = 'CHF'
        ..place = Place(name: 'Bern', region: 'Bern, Switzerland', latitude: 46.9, longitude: 7.4, country: 'CH')
        ..ai = false;
      await finishFirstStart(db, s, c, Region.of(zone: 'Europe/Zurich'));
      final next = await again(db);
      expect(next.name, 'Alex');
      expect(next.currency, 'CHF');
      expect(next.aiEnabled, isFalse);
      expect(next.raw(startCountryKey), 'CH');
      expect(barIds(next), ['wallet', 'app:uni', 'calendar', 'apps']);
      expect(sideMenuIds(next), ['wallet', 'app:uni', 'calendar', 'apps']);
      expect((await db.watchCities().first).single.name, 'Bern');
      expect((await db.watchSpaces().first).single.name, 'University');
      expect((await db.watchCalendars().first).map((x) => x.name), containsAll(['Personal', 'Study']));
    });

    test('every choice gets a page on the bar as long as there is room, and is in the menu', () {
      for (final u in StartUse.values) {
        expect(barFor({u}), containsAll([...u.pages, 'apps']));
        expect(menuFor({u}), containsAll(u.pages));
      }
      final all = StartUse.values.toSet();
      expect(barFor(all), hasLength(4));
      expect(menuFor(all).toSet(), {for (final u in all) ...u.pages, 'apps'});
    });

    test('a ready-made space is one with that of another device, and its older name loses', () async {
      final (server, _) = await make(old: true);
      final job = (await server.watchSpaces().first).first;
      await server.saveSpace(job.toCompanion(true).copyWith(name: const Value('Bakery')));
      final (db, _) = await make();
      await db.addReadySpaces(job: true, university: true);
      await db.addReadySpaces(job: true, university: true); // Twice adds nothing.
      expect(await db.watchSpaces().first, hasLength(2));

      final a = SyncEngine(db), b = SyncEngine(server);
      await b.setRole('server');
      await a.setRole('client');
      await tick();
      await roundTrip(a, b);
      for (final d in [db, server]) {
        expect((await d.watchSpaces().first).map((x) => x.name).toSet(), {'Bakery', 'University'});
        expect((await d.watchCalendars().first).map((x) => x.name).toSet(), {'Personal', 'Work', 'Study'});
      }
    });

    test('a space that was deleted can be set up again and stays', () async {
      final (db, _) = await make();
      await db.addReadySpaces(job: true);
      await db.customStatement('DELETE FROM spaces');
      await db.addReadySpaces(job: true);
      final gid = await db.customSelect('SELECT gid FROM spaces').getSingle();
      expect(gid.read<String>('gid'), isNot('seed-job'));
    });
  });

  group('neutral for new installs, unchanged for the others', () {
    test('news', () async {
      final news = NewsService.instance;
      final (_, old) = await make(old: true);
      expect(news.sources(old), defaultNewsSources);
      expect(topicsFor(old, news.sources(old)), newsTopics);

      final (db, s) = await make();
      Future<Set<String>> topics(String country) async {
        await s.setRaw(startCountryKey, country);
        return topicsFor(s, news.sources(s)).toSet();
      }

      expect(await topics('FR'), isNot(anyOf(contains('Greece'), contains('Netherlands'))));
      expect(await topics('GR'), allOf(contains('Greece'), isNot(contains('Netherlands'))));
      expect(await topics('NL'), allOf(contains('Netherlands'), isNot(contains('Greece'))));
      await db.readSettings();
    });

    test('shops', () async {
      final (_, old) = await make(old: true);
      expect(shopsKnown(old), isTrue);
      expect(cheapestMap(old), defaultCheapest);

      final (_, s) = await make();
      await s.setRaw(startCountryKey, 'FR');
      expect(shopsKnown(s), isFalse);
      expect(suggestStore('Pasta', cheapestMap(s), const {}), '');
      await s.setRaw(startCountryKey, 'NL');
      expect(shopsKnown(s), isTrue);
      expect(shoppingCity(s), '');
      expect(shoppingPrompt(['Pasta'], shoppingCity(s)), contains('I shop in the Netherlands.'));
    });
  });

  test('the time zone says where someone is, before the language of the phone', () {
    final r = Region.of(zone: 'Europe/Amsterdam', locale: 'US');
    expect((r.country, r.city, r.currency, r.unit), ('NL', 'Amsterdam', 'EUR', TempUnit.celsius));
    expect(Region.of(zone: 'America/New_York').city, 'New York');
    expect(Region.of(zone: 'UTC', locale: 'GB').currency, 'GBP');
    expect(Region.of(zone: 'Etc/GMT-1').city, isNull);
    final none = Region.of(locale: '419');
    expect((none.country, none.currency), (null, 'EUR'));
    // The Athens in Georgia is not the one meant.
    Place athens(String country) => Place(name: 'Athens', region: country, latitude: 1, longitude: 1, country: country);
    expect(Region.of(zone: 'Europe/Athens').pick([athens('US'), athens('GR')])!.country, 'GR');
    expect(Region.of(zone: 'Europe/Athens').pick([athens('US')]), isNull);
  });

  group('notifications', () {
    test('an install from before asks as it opens, once; a new one does not', () async {
      final (_, old) = await make(old: true);
      expect(asksAsItOpens(old), isTrue);
      await old.setRaw('asked-notifications', '1');
      expect(asksAsItOpens(old), isFalse);

      final (db, s) = await make();
      await needsFirstStart(db, s);
      expect(asksAsItOpens(s), isFalse);
      await finishFirstStart(db, s, StartChoices(), const Region());
      expect(asksAsItOpens(s), isFalse);
    });

    test('a new install asks when the first reminder is there, however it came', () async {
      final (db, s) = await make();
      await needsFirstStart(db, s);
      await finishFirstStart(db, s, StartChoices()..uses = {StartUse.work}, const Region());
      final r = Reminders.test(_Plugin());
      Future<bool> asks() async {
        await askWhenReminded(db, s, reminders: r);
        return s.raw(askedToNotifyKey) != null;
      }

      expect(await asks(), isFalse);
      final now = DateTime.now();
      await db.addTodo('No reminder', due: now.add(const Duration(days: 1)));
      await db.addTodo('Gone by', remindAt: now.subtract(const Duration(days: 1)));
      expect(await asks(), isFalse);
      await db.addTodo('Call the bank', remindAt: now.add(const Duration(hours: 1)));
      expect(await asks(), isTrue);
    });

    test('an event with a reminder counts too, and an old install is left alone', () async {
      final (db, s) = await make(old: true);
      final cal = (await db.watchCalendars().first).first.id;
      final at = DateTime.now().add(const Duration(days: 1));
      await db.saveEvent(
        EventsCompanion.insert(calendarId: cal, title: 'Dentist', start: at, end: at, remindMinutes: const Value(15)),
      );
      expect(await hasReminderToCome(db, DateTime.now()), isTrue);
      await askWhenReminded(db, s, reminders: Reminders.test(_Plugin()));
      expect(s.raw(askedToNotifyKey), isNull);
    });
  });
}
