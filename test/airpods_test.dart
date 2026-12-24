import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/ai/hub_agent.dart';
import 'package:hub/apps/airpods/aap.dart';
import 'package:hub/apps/airpods/airpods_link.dart';
import 'package:hub/apps/airpods/airpods_page.dart';
import 'package:hub/core/theme.dart';

List<int> hex(String s) => [for (final p in s.trim().split(RegExp(r'\s+'))) int.parse(p, radix: 16)];

class FakePods implements PodsBackend {
  final sent = <List<int>>[];
  final events$ = StreamController<Map<Object?, Object?>>.broadcast();
  Map<String, Object?> state = {
    'bluetooth': true,
    'enabled': true,
    'permission': true,
    'devices': [
      {'name': "Georgios's AirPods Pro", 'address': 'AA:BB', 'connected': true},
    ],
    'saved': null,
    'background': false,
    'autoPause': true,
  };
  String? connectedTo;
  Map<String, bool?> options = {};
  bool permissionAnswer = true;

  /// Whether the channel is open for sending.
  bool takes = true;

  @override
  Future<Map<String, Object?>> status() async => state;
  @override
  Future<bool> requestPermission() async {
    if (permissionAnswer) state = {...state, 'permission': true};
    return permissionAnswer;
  }

  @override
  Future<void> connect(String address) async => connectedTo = address;
  @override
  Future<void> disconnect() async {}
  @override
  Future<void> forget() async => connectedTo = null;
  @override
  Future<bool> send(Uint8List data) async {
    if (!takes) return false;
    sent.add(data);
    return true;
  }

  @override
  Future<void> setOptions({bool? background, bool? autoPause}) async =>
      options = {'background': background, 'autoPause': autoPause};
  @override
  Stream<Map<Object?, Object?>> get events => events$.stream;

  void link(String s, [String? error]) => events$.add({'kind': 'link', 'state': s, 'address': 'AA:BB', 'error': error});
  void packet(List<int> b) => events$.add({'kind': 'packet', 'data': Uint8List.fromList(b)});
}

/// What AirPods Pro 2 send right after the notification request (from the LibrePods docs).
final battery = hex('04 00 04 00 04 00 03 02 01 64 02 01 04 01 63 01 01 08 01 11 02 01');
final ancOn = hex('04 00 04 00 09 00 0D 02 00 00 00');
final caOn = hex('04 00 04 00 09 00 28 01 00 00 00');
final earsInLeftOut = hex('04 00 04 00 06 00 00 01');

void main() {
  group('protocol', () {
    test('opening messages match the documented bytes', () {
      expect(Aap.handshake, hex('00 00 04 00 01 00 02 00 00 00 00 00 00 00 00 00'));
      expect(Aap.notifications, hex('04 00 04 00 0F 00 FF FF FF FF'));
      expect(Aap.opening, hasLength(3));
    });

    test('control commands are 11 bytes', () {
      expect(Aap.control(Ctl.listeningMode, [3]), hex('04 00 04 00 09 00 0D 03 00 00 00'));
      expect(Aap.control(Ctl.adaptiveStrength, [50]), hex('04 00 04 00 09 00 2E 32 00 00 00'));
      expect(Aap.control(Ctl.clickHold, [1, 5]), hex('04 00 04 00 09 00 16 01 05 00 00'));
    });

    test('battery: left, right and case, charging and levels', () {
      final e = Aap.parse(battery)! as BatteryEvent;
      expect(e.parts[BudPart.right], const BatteryLevel(100));
      expect(e.parts[BudPart.left], const BatteryLevel(99, charging: true));
      expect(e.parts[BudPart.caseBox], const BatteryLevel(17));
    });

    test('battery: a disconnected part is left out', () {
      final e = Aap.parse(hex('04 00 04 00 04 00 02 02 01 50 02 01 08 01 30 04 01'))! as BatteryEvent;
      expect(e.parts.keys, [BudPart.right]);
    });

    test('broken and unknown messages do not throw', () {
      expect(Aap.parse([]), isNull);
      expect(Aap.parse(hex('04 00 04 00 04 00 05 02')), isA<BatteryEvent>());
      expect(Aap.parse(hex('04 00 04 00 06 00')), isNull);
      expect(Aap.parse(hex('04 00 04 00 77 00 01 02 03')), isNull);
      expect(Aap.parse(hex('01 00 04 00 04 00 03')), isNull);
    });

    test('ear detection, listening mode and speaking', () {
      final ear = Aap.parse(earsInLeftOut)! as EarEvent;
      expect((ear.primary, ear.secondary), (PodPlace.inEar, PodPlace.outOfEar));
      final c = Aap.parse(ancOn)! as ControlEvent;
      expect(ListeningMode.fromByte(c.value), ListeningMode.noiseCancellation);
      expect((Aap.parse(hex('04 00 04 00 4B 00 02 00 01 01'))! as SpeakingEvent).speaking, isTrue);
      expect((Aap.parse(hex('04 00 04 00 4B 00 02 00 01 09'))! as SpeakingEvent).speaking, isFalse);
    });

    test('device information', () {
      final raw = hex(
        '04 00 04 00 1d 00 02 d5 00 04 00 41 69 72 50 6f 64 73 20 50 72 6f 00 41 33 30 34 38 00 41 70 70 6c 65 '
        '20 49 6e 63 2e 00 51 58 4e 52 00 36 31 2e 31 00 36 31 2e 31 00',
      );
      final i = Aap.parse(raw)! as InfoEvent;
      expect(i.name, 'AirPods Pro');
      expect(i.model, 'A3048');
      expect(i.serial, 'QXNR');
      expect(i.firmware, '61.1');
    });

    test('rename', () {
      expect(Aap.rename('Pods'), hex('04 00 04 00 1A 00 01 04 00 50 6F 64 73'));
      expect(Aap.rename('x' * 50).length, 6 + 3 + 32);
      // Greek letters take two bytes: none is cut in half.
      expect(utf8.decode(Aap.rename('a${'\u03b1' * 20}').sublist(9)), 'a${'\u03b1' * 15}');
    });
  });

  group('controller', () {
    late FakePods fake;
    late AirPodsController c;
    setUp(() async {
      fake = FakePods();
      c = AirPodsController(backend: fake, supported: true);
      await c.start();
    });

    test('lists paired AirPods and connects', () async {
      expect(c.paired.single.address, 'AA:BB');
      await c.connect('AA:BB');
      expect(fake.connectedTo, 'AA:BB');
      expect(c.link, LinkState.connecting);
      fake.link('connected');
      await pumpEvents();
      expect(c.connected, isTrue);
    });

    test('state follows the messages, and the bud role swaps left and right', () async {
      fake.link('connected');
      for (final p in [battery, ancOn, caOn, earsInLeftOut]) {
        fake.packet(p);
      }
      await pumpEvents();
      expect(c.mode, ListeningMode.noiseCancellation);
      expect(c.isOn(Ctl.conversation), isTrue);
      expect(c.battery[BudPart.caseBox]!.percent, 17);
      expect((c.left, c.right), (PodPlace.inEar, PodPlace.outOfEar));
      fake.packet(hex('04 00 04 00 08 00 02 00 01'));
      await pumpEvents();
      expect((c.left, c.right), (PodPlace.outOfEar, PodPlace.inEar));
      expect(c.summary(), contains('L 99% charging'));
    });

    test('settings send the right bytes', () async {
      fake.link('connected');
      await pumpEvents();
      await c.setMode(ListeningMode.transparency);
      await c.setOn(Ctl.conversation, false);
      expect(fake.sent, [hex('04 00 04 00 09 00 0D 03 00 00 00'), hex('04 00 04 00 09 00 28 02 00 00 00')]);
      expect(c.mode, ListeningMode.transparency);
    });

    test('press and hold keeps at least two modes', () async {
      expect(c.cycle, {ListeningMode.noiseCancellation, ListeningMode.transparency});
      expect(await c.toggleCycle(ListeningMode.transparency), isFalse);
      expect(await c.toggleCycle(ListeningMode.adaptive), isTrue);
      expect(fake.sent.last, hex('04 00 04 00 09 00 1A 0E 00 00 00'));
    });

    test('a part out of reach keeps its level as last seen, no longer charging', () async {
      fake.link('connected');
      fake.packet(battery);
      await pumpEvents();
      expect(c.battery[BudPart.left]!.charging, isTrue);
      // Left goes out of reach (status 4).
      fake.packet(hex('04 00 04 00 04 00 01 04 01 00 04 01'));
      await pumpEvents();
      expect(c.battery[BudPart.left], const BatteryLevel(99, lastSeen: true));
      expect(c.summary(), contains('L 99% when last seen'));
      fake.packet(battery);
      await pumpEvents();
      expect(c.battery[BudPart.left], const BatteryLevel(99, charging: true));
    });

    test('a setting that could not be sent goes back to what it was', () async {
      fake.link('connected');
      fake.packet(ancOn);
      await pumpEvents();
      fake.takes = false;
      expect(await c.setMode(ListeningMode.transparency), isFalse);
      expect(c.mode, ListeningMode.noiseCancellation);
      expect(c.value(Ctl.listeningMode), ListeningMode.noiseCancellation.byte);
    });

    test('the same message again does not redraw anything', () async {
      fake.link('connected');
      for (final p in [battery, ancOn, earsInLeftOut]) {
        fake.packet(p);
      }
      await pumpEvents();
      var redraws = 0;
      c.addListener(() => redraws++);
      for (final p in [battery, ancOn, earsInLeftOut]) {
        fake.packet(p);
      }
      await pumpEvents();
      expect(redraws, 0);
    });

    test('a closed link clears the old state', () async {
      fake.link('connected');
      fake.packet(battery);
      await pumpEvents();
      fake.link('closed');
      await pumpEvents();
      expect(c.battery, isEmpty);
      expect(c.connected, isFalse);
    });

    test('permission flow', () async {
      fake.state = {...fake.state, 'permission': false};
      await c.refresh();
      expect(c.link, LinkState.noPermission);
      await c.allowBluetooth();
      expect(fake.connectedTo, 'AA:BB');
    });

    test('options go to the phone', () async {
      await c.setBackground(true);
      expect(fake.options['background'], isTrue);
      await c.setAutoPause(false);
      expect(fake.options['autoPause'], isFalse);
    });

    test('unsupported platforms never touch the channel', () async {
      final w = AirPodsController(backend: fake, supported: false);
      await w.start();
      expect(w.link, LinkState.unsupported);
      expect(w.summary(), contains('Android'));
    });
  });

  group('AI', () {
    test('the agent can propose a listening mode', () {
      final a = AgentAction('airpods', {'mode': 'noise_cancellation'});
      expect(a.valid, isTrue);
      expect(a.verb, 'Switch');
      expect(a.summary, 'Noise cancellation');
      expect(AgentAction('airpods', {'mode': 'loud'}).valid, isFalse);
    });
  });

  group('page', () {
    Future<(FakePods, AirPodsController)> open(WidgetTester tester, {bool connected = true}) async {
      final fake = FakePods();
      final c = AirPodsController(backend: fake, supported: true);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: AirPodsPage(controller: c),
        ),
      );
      await tester.pump();
      if (connected) {
        fake.link('connected');
        for (final p in [battery, ancOn, caOn, earsInLeftOut, hex('04 00 04 00 09 00 34 01 00 00 00')]) {
          fake.packet(p);
        }
        await tester.pump();
        await tester.pump();
      }
      return (fake, c);
    }

    testWidgets('not connected: picks from paired AirPods', (tester) async {
      final (fake, _) = await open(tester, connected: false);
      expect(find.text("Georgios's AirPods Pro"), findsOneWidget);
      await tester.tap(find.text("Georgios's AirPods Pro"));
      await tester.pump();
      expect(fake.connectedTo, 'AA:BB');
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    testWidgets('connected: battery, modes and switches', (tester) async {
      final (fake, c) = await open(tester);
      expect(find.text('99%'), findsOneWidget);
      expect(find.text('17%'), findsOneWidget);
      expect(find.text('Charging'), findsOneWidget);
      expect(find.text('Conversation awareness'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Transparency').first);
      await tester.pump();
      expect(c.mode, ListeningMode.transparency);
      expect(fake.sent.last, hex('04 00 04 00 09 00 0D 03 00 00 00'));
      await tester.tap(find.text('Conversation awareness'));
      await tester.pump();
      expect(fake.sent.last, hex('04 00 04 00 09 00 28 02 00 00 00'));
    });

    testWidgets('connected page fits a small phone in dark mode with big text', (tester) async {
      tester.view.physicalSize = const Size(320 * 3, 640 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final fake = FakePods();
      final c = AirPodsController(backend: fake, supported: true);
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: MaterialApp(
            theme: buildTheme(Brightness.dark),
            home: AirPodsPage(controller: c),
          ),
        ),
      );
      await tester.pump();
      fake.link('connected');
      for (final p in [battery, ancOn, caOn, earsInLeftOut]) {
        fake.packet(p);
      }
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.drag(find.byType(ListView).first, const Offset(0, -2000));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('Windows explains where the controls are', (tester) async {
      final c = AirPodsController(backend: FakePods(), supported: false);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: AirPodsPage(controller: c),
        ),
      );
      await tester.pump();
      expect(find.text('AirPods controls are on your phone'), findsOneWidget);
    });
  });
}

Future<void> pumpEvents() => Future<void>.delayed(Duration.zero);
