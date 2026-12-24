import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../../core/settings.dart';
import 'ai_service.dart';
import 'voice_win32.dart';

/// How voice messages work in AI chat: 'device' (free on-device dictation) or 'gemini'
/// (records audio and transcribes via Google Gemini API or OpenRouter).
const voiceModeKey = 'ai.voice.mode';

/// 'off' inserts the transcript into the text field instead of sending immediately.
const voiceAutoSendKey = 'ai.voice.autoSend';

/// Keystore entry name for a standalone Google Gemini API key (optional; OpenRouter also works).
const geminiVoiceKeyName = 'ai-key-gemini';

/// 'device' or 'gemini'. Defaults to free on-device dictation on phones and Gemini on Windows.
String voiceMode(AppSettings s) {
  final raw = s.raw(voiceModeKey);
  if (raw == 'gemini' || raw == 'device') return raw!;
  return Platform.isWindows ? 'gemini' : 'device';
}

bool voiceAutoSend(AppSettings s) => s.raw(voiceAutoSendKey) != 'off';

/// Bridges native voice capture (Android SpeechRecognizer + MediaRecorder, Windows waveaudio)
/// and Gemini/OpenRouter audio transcription.
class VoiceService {
  VoiceService() {
    _channel.setMethodCallHandler(_handleNative);
  }

  static const _channel = MethodChannel('app.hub.personal/voice');
  static VoiceService? _active;
  static bool? debugOverrideAndroid;

  static bool get _isAndroid => debugOverrideAndroid ?? Platform.isAndroid;
  static const _geminiPrompt =
      'Transcribe this spoken voice message accurately in its original language(s) '
      '(such as English, Greek, or Dutch, keeping mixed-language or technical terms verbatim). '
      'Return ONLY the exact transcription text with proper punctuation, no preamble or quotes.';

  final _winRecorder = WinVoiceRecorder();

  void Function(String text)? onPartial;
  void Function(String text)? onFinal;

  /// [code] is Android's SpeechRecognizer error number when there is one.
  void Function(String message, int? code)? onError;

  /// Microphone loudness while dictating, 0 (quiet) to 1 (loud), about ten times a second.
  final level = ValueNotifier<double>(0);

  /// Android SpeechRecognizer errors that only mean "this listening round ended": the recognizer stopped by
  /// itself (silence, nothing matched, its service disconnected, busy restarting). While the user is still
  /// holding the mic these are not failures; dictation simply starts the next round.
  static const roundEndedCodes = {
    5, // ERROR_CLIENT
    6, // ERROR_SPEECH_TIMEOUT
    7, // ERROR_NO_MATCH
    8, // ERROR_RECOGNIZER_BUSY
    11, // ERROR_SERVER_DISCONNECTED
  };

  /// Whether an error with [code] means the round ended rather than that voice typing cannot work.
  static bool isRoundEnded(int? code) => code != null && roundEndedCodes.contains(code);

  bool _disposed = false;

  Future<dynamic> _handleNative(MethodCall call) async {
    if (_disposed) return null;
    switch (call.method) {
      case 'onDictationPartial':
        onPartial?.call('${call.arguments ?? ''}');
      case 'onDictationFinal':
        onFinal?.call('${call.arguments ?? ''}');
      case 'onDictationLevel':
        // Android reports roughly -2 dB (silence) to 10 dB (loud speech).
        final db = (call.arguments as num?)?.toDouble() ?? -2;
        level.value = ((db + 2) / 12).clamp(0.0, 1.0);
      case 'onDictationError':
        final a = call.arguments;
        if (a is Map) {
          onError?.call('${a['message'] ?? 'Voice typing stopped. Try again.'}', (a['code'] as num?)?.toInt());
        } else {
          onError?.call('${a ?? 'Voice typing stopped. Try again.'}', null);
        }
    }
    return null;
  }

  Future<bool> isDictationAvailable() async {
    if (!_isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('isDictationAvailable') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Listens for [language], such as "en-US"; without one, for the phone's own language.
  Future<bool> startDictation({String? language}) async {
    if (!_isAndroid) {
      throw const AiException('Free on-device dictation is available on Android. Use Gemini Voice on desktop.');
    }
    _active = this;
    _channel.setMethodCallHandler(_handleNative);
    try {
      return await _channel.invokeMethod<bool>('startDictation', {'language': ?language}) ?? false;
    } on PlatformException catch (e) {
      throw AiException(e.message ?? 'Could not start dictation');
    }
  }

  Future<void> stopDictation() async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>('stopDictation');
    } catch (_) {}
  }

  Future<bool> startRecording() async {
    if (Platform.isWindows && debugOverrideAndroid != true) {
      final ok = await _winRecorder.start();
      if (!ok) throw const AiException('Could not access your Windows microphone.');
      return true;
    }
    if (!_isAndroid) {
      throw const AiException('Voice recording is available on Android and Windows.');
    }
    try {
      return await _channel.invokeMethod<bool>('startRecording') ?? false;
    } on PlatformException catch (e) {
      throw AiException(e.message ?? 'Could not start recording');
    }
  }

  Future<(Uint8List bytes, String format)?> stopRecording() async {
    String? path;
    if (Platform.isWindows) {
      final res = await _winRecorder.stop();
      if (res == null) return null;
      path = res.$1;
      try {
        final bytes = await File(path).readAsBytes();
        return (bytes, 'wav');
      } finally {
        try {
          await File(path).parent.delete(recursive: true);
        } catch (_) {}
      }
    }
    if (!Platform.isAndroid) return null;
    try {
      final map = await _channel.invokeMapMethod<String, dynamic>('stopRecording');
      path = map?['path'] as String?;
      if (path == null) return null;
      final file = File(path);
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      return (bytes, 'mp4');
    } on PlatformException catch (e) {
      throw AiException(e.message ?? 'Could not finish recording');
    } finally {
      if (path != null) {
        try {
          await File(path).delete();
        } catch (_) {}
      }
    }
  }

  Future<void> cancel() async {
    if (Platform.isWindows && debugOverrideAndroid != true) {
      await _winRecorder.cancel();
      return;
    }
    if (_isAndroid) {
      try {
        await _channel.invokeMethod<void>('cancelRecording');
      } catch (_) {}
    }
  }

  void dispose() {
    _disposed = true;
    level.dispose();
    if (identical(_active, this)) {
      _active = null;
      _channel.setMethodCallHandler(null);
    }
    unawaited(cancel());
  }

  /// Transcribes spoken audio using a Google Gemini API key if present, or otherwise via
  /// OpenRouter (`google/gemini-2.5-flash`). Returns the cleaned transcript text.
  static Future<String> transcribeAudio({
    required Uint8List bytes,
    required String format,
    required AiSetup ai,
    http.Client? client,
  }) async {
    if (bytes.isEmpty) throw const AiException('Recorded audio was empty.');
    final geminiKey = (await ai.keys.read(geminiVoiceKeyName))?.trim() ?? '';
    final orKey = await ai.keyFor(AiProvider.openrouter);
    if (geminiKey.isEmpty && orKey.isEmpty) {
      throw const AiException(
        'Add an OpenRouter or Google Gemini API key in AI settings for Gemini Voice, '
        'or switch to Free on-device dictation.',
      );
    }

    final httpClient = client ?? ai.client;
    final b64 = base64Encode(bytes);
    if (geminiKey.isNotEmpty) {
      return _transcribeWithGemini(httpClient, geminiKey, b64, format);
    }
    return _transcribeWithOpenRouter(httpClient, orKey, b64, format);
  }

  static Future<String> _transcribeWithGemini(
    http.Client client,
    String apiKey,
    String base64Audio,
    String format,
  ) async {
    final mime = switch (format) {
      'wav' => 'audio/wav',
      'mp3' => 'audio/mp3',
      _ => 'audio/mp4',
    };
    final uri = Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent')
        .replace(queryParameters: {'key': apiKey});
    final res = await client
        .post(
          uri,
          headers: const {'content-type': 'application/json'},
          body: jsonEncode({
            'contents': [
              {
                'parts': [
                  {'text': _geminiPrompt},
                  {
                    'inline_data': {'mime_type': mime, 'data': base64Audio},
                  },
                ],
              },
            ],
            'generationConfig': {'temperature': 0.0},
          }),
        )
        .timeout(const Duration(seconds: 60));
    final Map<String, dynamic> j;
    try {
      j = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    } catch (_) {
      throw AiException('Gemini returned an unreadable response (${res.statusCode}).', status: res.statusCode);
    }
    if (res.statusCode != 200) {
      final err = (j['error'] as Map?)?['message']?.toString() ?? 'Request failed (${res.statusCode})';
      throw AiException('Gemini: $err', status: res.statusCode);
    }
    final candidates = j['candidates'] as List? ?? const [];
    final first = candidates.isEmpty ? null : candidates.first as Map?;
    final parts = ((first?['content'] as Map?)?['parts'] as List?) ?? const [];
    final text = [
      for (final p in parts)
        if (p is Map && p['text'] != null) '${p['text']}',
    ].join(' ').trim();
    if (text.isEmpty) throw const AiException('Gemini did not catch any words. Try again.');
    return text;
  }

  static Future<String> _transcribeWithOpenRouter(
    http.Client client,
    String apiKey,
    String base64Audio,
    String format,
  ) async {
    final res = await client
        .post(
          Uri.parse('${AiClient.openRouterBase}/chat/completions'),
          headers: {
            'content-type': 'application/json',
            'authorization': 'Bearer $apiKey',
            ...AiClient.openRouterHeaders,
          },
          body: jsonEncode({
            'model': 'google/gemini-2.5-flash',
            // Room for a long message; a cut-off transcript would lose its end without a word.
            'max_tokens': 4096,
            'messages': [
              {
                'role': 'user',
                'content': [
                  {'type': 'text', 'text': _geminiPrompt},
                  {
                    'type': 'input_audio',
                    'input_audio': {'data': base64Audio, 'format': format},
                  },
                ],
              },
            ],
          }),
        )
        .timeout(const Duration(seconds: 60));
    final Map<String, dynamic> j;
    try {
      j = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    } catch (_) {
      throw AiException('OpenRouter returned an unreadable response (${res.statusCode}).', status: res.statusCode);
    }
    if (res.statusCode != 200) {
      final err = (j['error'] as Map?)?['message']?.toString() ?? 'Request failed (${res.statusCode})';
      throw AiException('OpenRouter: $err', status: res.statusCode);
    }
    final choices = j['choices'] as List? ?? const [];
    final msg = choices.isEmpty ? null : (choices.first as Map?)?['message'] as Map?;
    final text = '${msg?['content'] ?? ''}'.trim();
    if (text.isEmpty) throw const AiException('Gemini did not catch any words. Try again.');
    return text;
  }
}
