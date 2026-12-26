import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/ai/ai_chat_page.dart';
import 'package:hub/apps/ai/ai_service.dart';
import 'package:hub/apps/ai/mastra_agent.dart';
import 'package:hub/apps/ai/report_answer.dart';
import 'package:hub/core/brand.dart';
import 'package:hub/main.dart';

import 'ai_test.dart' show json;
import 'ai_tools_test.dart' show pumpSeeded, settle;

void main() {
  late http.Client Function() old;
  setUp(() {
    old = MastraAgent.newClient;
    MastraAgent.newClient = () => MockClient((r) async => json({'text': 'The moon is cheese.', 'actions': <Object>[]}));
  });
  tearDown(() => MastraAgent.newClient = old);

  Future<void> answered(WidgetTester t, String contact, Future<void> Function() body) =>
      pumpSeeded(t, (s) => s.setRaw(AiSettings.billing, 'mastra'), (db, s) async {
        await t.runAsync(() => s.setSync(mode: 'client', url: 'laptop:8787', token: 'key'));
        navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => AiChatPage(contact: contact)));
        await settle(t, 40);
        await t.enterText(find.byType(TextField).last, 'my secret question');
        await t.tap(find.byTooltip('Send').last);
        await settle(t);
        expect(find.text('The moon is cheese.'), findsOneWidget);
        await body();
        await t.pump(const Duration(seconds: 6));
      });

  testWidgets('without an address there is no report button', (t) async {
    expect(const AiChatPage().contact, supportEmail);
    await answered(t, '', () async => expect(find.byTooltip('Report this answer'), findsNothing));
  });

  testWidgets('shows exactly what is sent, and the conversation only when it is added', (t) async {
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'Clipboard.setData') copied = (c.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await answered(t, 'help@example.org', () async {
      await t.tap(find.byTooltip('Report this answer'));
      await settle(t, 30);
      String shown() => t.widget<Text>(find.byKey(const ValueKey('report-preview'))).data!;
      await t.tap(find.text('Not true'));
      await t.enterText(find.byKey(const ValueKey('report-said')), 'It is rock');
      await t.pump();
      expect(shown(), allOf(contains('To: help@example.org'), contains('Not true'), contains('It is rock')));
      expect(shown(), isNot(anyOf(contains('secret'), contains('cheese'))));
      await t.ensureVisible(find.byType(Switch));
      await t.tap(find.byType(Switch));
      await t.pump();
      expect(shown(), allOf(contains('my secret question'), contains('The moon is cheese.')));
      final all = shown();
      await t.ensureVisible(find.text('Copy text'));
      await t.tap(find.text('Copy text'));
      await settle(t, 30);
      expect(copied, all);
      expect(find.byKey(const ValueKey('report-preview')), findsNothing);
    });
  });

  test('a long answer is shortened, and that shows', () {
    final body = answerReport(reason: 'x', said: '', question: 'q', answer: 'a' * 5000).body;
    expect(body.length, lessThan(reportQuote + 300));
    expect(body, contains('(shortened)'));
  });
}
