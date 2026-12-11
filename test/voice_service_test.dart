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
    final transcript = await VoiceService.transcribeAudio(
      bytes: Uint8List.fromList([9, 8, 7]),
      format: 'wav',
      ai: ai,
    );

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
}
