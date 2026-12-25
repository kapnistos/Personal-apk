// A new install hears which company gets a question before the first one goes there.
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/ai/ai_chat_page.dart';
import 'package:hub/apps/ai/ai_provider_note.dart';
import 'package:hub/apps/ai/ai_service.dart';
import 'package:hub/core/ai_access.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/main.dart';

import 'ai_test.dart' show json, openAiOk;
import 'ai_tools_test.dart' show pumpSeeded, settle;

void main() {
  late http.Client Function() oldClient;
  late AiKeyStore oldStore;
  late int sent;
  setUp(() {
    oldClient = AiSetup.newClient;
    oldStore = AiSetup.store;
    sent = 0;
    AiSetup.store = MemoryAiKeyStore()
      ..values['ai-key-openrouter'] = 'k'
      ..values['ai-key-openai'] = 'k';
    AiSetup.newClient = () => MockClient((r) async {
      sent++;
      return json(openAiOk('Hello.'));
    });
  });
  tearDown(() {
    AiSetup.newClient = oldClient;
    AiSetup.store = oldStore;
  });

  Future<void> chat(WidgetTester t, {required bool fresh, required Future<void> Function(AppSettings s) body}) =>
      pumpSeeded(
        t,
        (s) {
          s.setRaw(aiNewInstallKey, fresh ? 'on' : '');
          s.setRaw(aiAccessKey, fresh ? AiAccess.none.encode() : '');
          s.setRaw(AiSettings.billing, 'api');
          s.setRaw(AiSettings.model, 'openrouter');
          s.setRaw(AiSettings.openrouterModel, 'some/model');
        },
        (db, s) async {
          navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const AiChatPage()));
          await settle(t, 40);
          await body(s);
          await t.pump(const Duration(seconds: 6));
        },
      );

  Future<void> ask(WidgetTester t, String text) async {
    await t.enterText(find.byType(TextField).last, text);
    await t.tap(find.byTooltip('Send').last);
    await settle(t);
  }

  testWidgets('once for each company, and nothing goes before a yes', (t) async {
    await chat(
      t,
      fresh: true,
      body: (s) async {
        await ask(t, 'hello there');
        expect(find.text('Your question goes to OpenRouter'), findsOneWidget);
        expect(find.textContaining('your first name and your currency'), findsOneWidget);
        expect(sent, 0);
        await t.tap(find.text("Don't send"));
        await settle(t, 30);
        expect(sent, 0);
        expect(t.widget<TextField>(find.byType(TextField).last).controller!.text, 'hello there');
        await t.tap(find.byTooltip('Send').last);
        await settle(t, 30);
        await t.tap(find.text('Send'));
        await settle(t);
        expect(sent, 1);
        await ask(t, 'again');
        expect(sent, 2);
        await t.runAsync(() => s.setRaw(AiSettings.model, 'openai.mini'));
        await settle(t, 10);
        await ask(t, 'and you?');
        expect(find.text('Your question goes to OpenAI'), findsOneWidget);
        expect(sent, 2);
        await t.tap(find.text('Send'));
        await settle(t);
        expect(sent, 3);
      },
    );
  });

  testWidgets('who had Ember before is not asked', (t) async {
    await chat(
      t,
      fresh: false,
      body: (s) async {
        await ask(t, 'hello there');
        expect(find.textContaining('Your question goes'), findsNothing);
        expect(sent, 1);
      },
    );
  });

  test('each way to answer names who gets the question', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final s = AppSettings(db);
    Future<AiCompany> at(String billing, [String? model]) async {
      await s.setRaw(AiSettings.billing, billing);
      if (model != null) await s.setRaw(AiSettings.model, model);
      return AiCompany.of(s);
    }

    expect((await at('plan')).id, 'anthropic');
    expect((await at(AiSettings.claudeCode)).id, 'anthropic');
    expect((await at('api', 'anthropic.haiku')).id, 'anthropic');
    expect((await at(AiSettings.mastra)).id, 'mastra');
    expect((await at('api', 'openrouter')).sentence, contains('passes it on'));
  });
}
