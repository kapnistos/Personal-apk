import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/ai/ai_chat_page.dart';
import 'package:hub/apps/ai/ai_service.dart';
import 'package:hub/apps/ai/voice_service.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';

void main() {
  test('transcribeAudio uses direct Gemini API when Gemini key is saved', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final settings = AppSettings(db);
    await settings.load();
    final keys = MemoryAiKeyStore()
      ..values[geminiVoiceKeyName] = 'AIzaTestKey123'
      ..values['ai-key-openrouter'] = 'sk-or-fallback';

    Uri? seenUri;
    Map<String, dynamic>? seenBody;
    final client = MockClient((r) async {
      seenUri = r.url;
      seenBody = jsonDecode(r.body) as Map<String, dynamic>;
      return http.Response(
        jsonEncode({
          'candidates': [
            {
              'content': {
                'parts': [
                  {'text': 'Remind me to buy oat milk tomorrow morning.'},
                ],
              },
            },
          ],
        }),
        200,
      );
    });

    final ai = AiSetup(settings, keys: keys, httpClient: client);
    final transcript = await VoiceService.transcribeAudio(
      bytes: Uint8List.fromList([1, 2, 3, 4]),
      format: 'mp4',
      ai: ai,
    );

    expect(transcript, 'Remind me to buy oat milk tomorrow morning.');
    expect(seenUri?.host, 'generativelanguage.googleapis.com');
    expect(seenUri?.queryParameters['key'], 'AIzaTestKey123');
    final parts = ((seenBody?['contents'] as List).first as Map)['parts'] as List;
    expect((parts[1] as Map)['inline_data'], {
      'mime_type': 'audio/mp4',
      'data': base64Encode([1, 2, 3, 4]),
    });
  });

  test('transcribeAudio falls back to OpenRouter google/gemini-2.5-flash when no Gemini key exists', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final settings = AppSettings(db);
    await settings.load();
    final keys = MemoryAiKeyStore()..values['ai-key-openrouter'] = 'sk-or-test';

    Uri? seenUri;
    Map<String, dynamic>? seenBody;
    final client = MockClient((r) async {
      seenUri = r.url;
      seenBody = jsonDecode(r.body) as Map<String, dynamic>;
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'content': 'Log 12 euro lunch at Albert Heijn.'},
            },
          ],
        }),
        200,
      );
    });

    final ai = AiSetup(settings, keys: keys, httpClient: client);
    final transcript = await VoiceService.transcribeAudio(bytes: Uint8List.fromList([9, 8, 7]), format: 'wav', ai: ai);

    expect(transcript, 'Log 12 euro lunch at Albert Heijn.');
    expect(seenUri?.host, 'openrouter.ai');
    expect(seenBody?['model'], 'google/gemini-2.5-flash');
    final content = ((seenBody?['messages'] as List).first as Map)['content'] as List;
    expect((content[1] as Map)['input_audio'], {
      'data': base64Encode([9, 8, 7]),
      'format': 'wav',
    });
  });

  test('transcribeAudio throws descriptive AiException when neither key exists', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final settings = AppSettings(db);
    await settings.load();
    final ai = AiSetup(settings, keys: MemoryAiKeyStore(), httpClient: MockClient((_) async => http.Response('', 500)));

    await expectLater(
      () => VoiceService.transcribeAudio(bytes: Uint8List.fromList([1]), format: 'mp4', ai: ai),
      throwsA(isA<AiException>()),
    );
  });

  test('voice settings helpers persist mode and auto-send preference', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final settings = AppSettings(db);
    await settings.load();

    expect(voiceAutoSend(settings), isTrue);
    await settings.setRaw(voiceModeKey, 'gemini');
    await settings.setRaw(voiceAutoSendKey, 'off');
    expect(voiceMode(settings), 'gemini');
    expect(voiceAutoSend(settings), isFalse);
  });

  testWidgets('holding mic starts recording, sliding up locks hands-free, and cancel stops it', (tester) async {
    VoiceService.debugOverrideAndroid = true;
    addTearDown(() => VoiceService.debugOverrideAndroid = null);

    const channel = MethodChannel('app.hub.personal/voice');
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'startDictation') return true;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));

    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    await tester.runAsync(() async {
      await settings.load();
      await settings.setRaw(voiceModeKey, 'device');
    });

    await tester.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: MaterialApp(
          theme: ThemeData(platform: TargetPlatform.android),
          home: const AiChatPage(inTab: true),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    final mic = find.byKey(const ValueKey('voice-mic-hold'));
    expect(mic, findsOneWidget);

    final gesture = await tester.startGesture(tester.getCenter(mic));
    // Hold 200ms (> 120ms threshold) -> recording starts and floating lock pill appears.
    await tester.pump(const Duration(milliseconds: 200));
    expect(calls, contains('startDictation'));
    expect(find.text('← Slide to cancel'), findsOneWidget);

    // Slide up -70px -> locks hands-free; releasing finger keeps recording active with Send & Cancel buttons.
    await gesture.moveBy(const Offset(0, -70));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byTooltip('Send voice message'), findsOneWidget);
    expect(find.byTooltip('Cancel voice message'), findsOneWidget);

    // Tap cancel -> stops cleanly.
    await tester.tap(find.byTooltip('Cancel voice message'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(calls, contains('cancelRecording'));
    expect(find.byTooltip('Send voice message'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
    await tester.runAsync(db.close);
  });

  group('free dictation keeps going like a WhatsApp voice note', () {
    const channel = MethodChannel('app.hub.personal/voice');

    Future<void> native(WidgetTester tester, String method, [Object? args]) async {
      final data = const StandardMethodCodec().encodeMethodCall(MethodCall(method, args));
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(channel.name, data, (_) {});
      await tester.pump();
    }

    Future<(List<String>, AppDatabase)> open(WidgetTester tester) async {
      VoiceService.debugOverrideAndroid = true;
      addTearDown(() => VoiceService.debugOverrideAndroid = null);
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'startDictation') return true;
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
      final db = AppDatabase(NativeDatabase.memory());
      final settings = AppSettings(db);
      await tester.runAsync(() async {
        await settings.load();
        await settings.setRaw(voiceModeKey, 'device');
        await settings.setRaw(voiceAutoSendKey, 'off');
        await settings.setRaw(AiSettings.billing, 'api');
      });
      final store = AiSetup.store;
      AiSetup.store = MemoryAiKeyStore();
      addTearDown(() => AiSetup.store = store);
      await tester.pumpWidget(
        Hub(
          db: db,
          settings: settings,
          child: MaterialApp(
            theme: ThemeData(platform: TargetPlatform.android),
            home: const AiChatPage(inTab: true),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      return (calls, db);
    }

    Future<void> close(WidgetTester tester, AppDatabase db) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
      await tester.runAsync(db.close);
    }

    testWidgets('a "service disconnected" error (11) while holding shows no message and listens again', (tester) async {
      final (calls, db) = await open(tester);
      final gesture = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('voice-mic-hold'))));
      await tester.pump(const Duration(milliseconds: 200));
      expect(calls.where((c) => c == 'startDictation'), hasLength(1));

      await native(tester, 'onDictationPartial', 'hello');
      await tester.pump(const Duration(seconds: 2));
      await native(tester, 'onDictationError', {'code': 11, 'message': 'Voice typing stopped. Try again.'});
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.byType(SnackBar), findsNothing);
      expect(find.textContaining('Voice typing stopped'), findsNothing);
      // Still recording, and a new listening round started by itself.
      expect(calls.where((c) => c == 'startDictation'), hasLength(2));
      expect(find.text('hello'), findsOneWidget);

      await gesture.moveBy(const Offset(0, -70)); // lock, so letting go keeps recording
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byTooltip('Send voice message'), findsOneWidget);
      await tester.tap(find.byTooltip('Cancel voice message'));
      await tester.pump(const Duration(milliseconds: 100));
      await close(tester, db);
    });

    testWidgets('words from every round are kept, and a late error after stopping is silent', (tester) async {
      final (calls, db) = await open(tester);
      final gesture = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('voice-mic-hold'))));
      await tester.pump(const Duration(milliseconds: 200));
      await gesture.moveBy(const Offset(0, -70));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 100));

      // Round one ends by itself after a pause; round two starts quietly.
      await native(tester, 'onDictationPartial', 'buy milk');
      await tester.pump(const Duration(seconds: 2));
      await native(tester, 'onDictationFinal', 'buy milk');
      await tester.pump(const Duration(milliseconds: 500));
      expect(calls.where((c) => c == 'startDictation'), hasLength(2));
      await native(tester, 'onDictationPartial', 'and eggs');
      expect(find.text('buy milk and eggs'), findsOneWidget);

      // Send: Android answers stopListening with "no match" instead of a final result.
      await tester.tap(find.byTooltip('Send voice message'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(calls, contains('stopDictation'));
      await native(tester, 'onDictationError', {'code': 7, 'message': "Didn't catch that."});
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(SnackBar), findsNothing);
      expect(find.textContaining('buy milk and eggs'), findsWidgets);
      expect(find.byTooltip('Send voice message'), findsNothing);
      await close(tester, db);
    });

    testWidgets('a round that ends twice (results, then "no match") starts only one new round', (tester) async {
      final (calls, db) = await open(tester);
      final gesture = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('voice-mic-hold'))));
      await tester.pump(const Duration(milliseconds: 200));
      await gesture.moveBy(const Offset(0, -70));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 100));
      await native(tester, 'onDictationPartial', 'call the dentist');
      await native(tester, 'onDictationFinal', 'call the dentist');
      await native(tester, 'onDictationError', {'code': 7, 'message': "Didn't catch that."});
      await native(tester, 'onDictationFinal', 'call the dentist');
      await tester.pump(const Duration(milliseconds: 600));
      expect(calls.where((c) => c == 'startDictation'), hasLength(2), reason: 'the first round and one more');
      expect(find.text('call the dentist'), findsOneWidget, reason: 'the words are not doubled');
      expect(find.byType(SnackBar), findsNothing);
      await tester.tap(find.byTooltip('Cancel voice message'));
      await tester.pump(const Duration(milliseconds: 100));
      await close(tester, db);
    });

    testWidgets('a real problem stops recording, shows one message and keeps the words', (tester) async {
      final (_, db) = await open(tester);
      final gesture = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('voice-mic-hold'))));
      await tester.pump(const Duration(milliseconds: 200));
      await native(tester, 'onDictationPartial', 'call mum');
      await native(tester, 'onDictationError', {'code': 9, 'message': 'Ember needs the microphone.'});
      await tester.pump(const Duration(milliseconds: 100));
      await native(tester, 'onDictationError', {'code': 9, 'message': 'Ember needs the microphone.'});
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Ember needs the microphone.'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'call mum'), findsOneWidget);
      await gesture.up();
      await tester.pump(const Duration(seconds: 5));
      await close(tester, db);
    });
  });
}
