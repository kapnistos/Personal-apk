// What Google Play looks at, kept as it should be: the Android settings, the privacy link, licences, and what the error
// log keeps.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/diagnostics.dart';
import 'package:hub/core/licences.dart';
import 'package:hub/core/links.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/shell/settings_page.dart';

import 'widget_test.dart' show pumpWithDb;

String read(String path) => File(path).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  test('Android: no unencrypted pages, no backup by Google, and only these screens are open to other apps', () {
    final manifest = read('android/app/src/main/AndroidManifest.xml');
    expect(manifest, contains('android:usesCleartextTraffic="false"'));
    expect(manifest, contains('android:allowBackup="false"'));
    final open = [
      for (final part in RegExp(r'<(activity|service|receiver|provider)\b[^>]*>').allMatches(manifest))
        if (part[0]!.contains('android:exported="true"')) RegExp(r'android:name="([^"]+)"').firstMatch(part[0]!)![1],
    ];
    // A new one needs a look at what a stranger's app could do with it, then a line here.
    const looked = {
      '.MainActivity',
      '.ShareReceiverActivity',
      '.QuickActivity',
      '.QuickTileService',
      '.TalkActivity',
      '.TalkTileService',
    };
    expect(open.toSet().difference(looked), isEmpty);
    expect(open, contains('.MainActivity'));
  });

  test('Ember starts with the rule about unencrypted connections in place', () {
    expect(read('lib/main.dart'), contains('HttpOverrides.global = PlainHttp();'));
  });

  test('Android: a phone or tablet without Bluetooth, microphone or location can still get Ember', () {
    final manifest = read('android/app/src/main/AndroidManifest.xml');
    for (final f in ['bluetooth', 'microphone', 'location', 'location.network']) {
      expect(manifest, contains('android:name="android.hardware.$f" android:required="false"'));
    }
  });

  test('Android: the target stays 36 until Ember asks for the home network', () {
    final gradle = read('android/app/build.gradle.kts');
    final target = int.parse(RegExp(r'targetSdk = (\d+)').firstMatch(gradle)![1]!);
    expect(target, greaterThanOrEqualTo(36));
    if (target > 36) {
      expect(read('android/app/src/main/AndroidManifest.xml'), contains('android.permission.ACCESS_LOCAL_NETWORK'));
    }
  });

  test('the error log leaves out what may be private', () {
    final log = Diagnostics(file: () async => null);
    log.record(
      "SqliteException(19): failed, constraint failed\n  Causing statement: INSERT INTO notes VALUES (?), "
      "parameters: Call the doctor\nabout Alex",
      null,
    );
    expect(log.errors.first.message, contains('INSERT INTO notes'));
    expect(log.errors.first.message, isNot(contains('doctor')));
    expect(log.errors.first.message, isNot(contains('Alex')));
    log.record('ClientException: Failed, uri=https://calendar.example.com/private-abc123/basic.ics?key=s3cret', null);
    expect(log.errors.first.message, 'ClientException: Failed, uri=https://calendar.example.com/…');
    log.record('Could not open https://alex:pw@example.com', null);
    expect(log.errors.first.message, 'Could not open https://example.com');
    log.record('HttpException: http://192.168.1.20:8787 hung up', null);
    expect(log.errors.first.message, 'HttpException: http://192.168.1.20:8787 hung up');
  });

  testWidgets('About leads to the privacy policy and to the licences, with the font among them', (t) async {
    expect(Uri.parse(privacyPolicyUrl).isScheme('https'), isTrue);
    addFontLicences();
    final all = await t.runAsync(() => LicenseRegistry.licenses.toList());
    final inter = all!.where((l) => l.packages.contains('Inter')).single;
    expect(inter.paragraphs.map((p) => p.text).join(' '), contains('SIL OPEN FONT LICENSE'));

    await pumpWithDb(
      t,
      (db, s) => Hub(
        db: db,
        settings: s,
        child: MaterialApp(theme: buildTheme(Brightness.light), home: const AboutPage()),
      ),
      (_) async {
        expect(find.text('Privacy policy'), findsOneWidget);
        await t.tap(find.text('Open source licences'));
        // It reads the licences a few at a time.
        for (var i = 0; i < 60 && find.text('Inter').evaluate().isEmpty; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await t.pump(const Duration(milliseconds: 100));
        }
        expect(find.byType(LicensePage), findsOneWidget);
        expect(find.text('Inter'), findsOneWidget);
      },
    );
  });
}
