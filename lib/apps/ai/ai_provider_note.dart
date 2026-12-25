import 'package:flutter/material.dart';

import '../../core/ai_access.dart';
import '../../core/settings.dart';
import 'agent_activity.dart';
import 'ai_access_page.dart';
import 'ai_service.dart';

/// The companies this device was told about, by [AiCompany.id], one a line. On this device only, as the choice itself.
const aiToldKey = 'device.ai.told';

/// Who gets a question with the settings as they are.
class AiCompany {
  const AiCompany(this.id, this.name, this.goes);

  factory AiCompany.of(AppSettings s) {
    final ai = AiSetup(s);
    if (ai.useMastra) {
      return const AiCompany(
        'mastra',
        'the agent on your computer',
        'to the Ember agent on your own computer, and from there to the AI company set up on it',
      );
    }
    if (!ai.useApi) return const AiCompany('anthropic', 'Anthropic', 'to Anthropic, the company behind Claude');
    final p = ai.model.provider;
    return switch (p) {
      AiProvider.openrouter => const AiCompany(
        'openrouter',
        'OpenRouter',
        'to OpenRouter, which passes it on to the company whose model answers',
      ),
      // A server of the owner's choice: another address is another company.
      AiProvider.llama => switch (ai.endpointHost) {
        final host => AiCompany('llama@$host', host, 'to $host, the server you set up'),
      },
      _ => AiCompany(p.name, p.label, 'to ${p.label}'),
    };
  }

  final String id;
  final String name;

  /// "to Anthropic, …", after "Your question goes".
  final String goes;

  /// What goes along with every question, in one sentence.
  String get sentence =>
      'Your question goes $goes. The earlier messages of the chat, your first name and your currency go along.';
}

Set<String> _told(AppSettings s) => {...(s.raw(aiToldKey) ?? '').split('\n').where((x) => x.isNotEmpty)};

/// Whether the next question is the first to its company. Only on a new install: who had Ember before is not asked.
bool aiCompanyToTell(AppSettings s) =>
    (s.raw(aiNewInstallKey) ?? '').isNotEmpty && !_told(s).contains(AiCompany.of(s).id);

Future<void> aiCompanyTold(AppSettings s) =>
    s.setRaw(aiToldKey, {..._told(s), AiCompany.of(s).id}.join('\n'), quiet: true);

/// Says which company gets the question and what is sent. True when it may go; nothing is sent before that.
Future<bool> tellAiCompany(BuildContext context) async {
  final settings = context.settingsOnce;
  final who = AiCompany.of(settings);
  final yes = await showDialog<bool>(
    context: context,
    builder: (d) {
      final access = aiAccessOf(d.settings);
      final reads = [
        for (final a in aiAreas)
          if (access.reads(a.id)) a.title,
      ];
      return AlertDialog(
        title: Text('Your question goes to ${who.name}'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(who.sentence),
              const SizedBox(height: 12),
              Text(
                reads.isEmpty
                    ? 'Nothing else in Ember is sent: you switched it all off for AI.'
                    : 'For the answer it can also get what you allow: ${reads.join(', ')}.',
              ),
              const SizedBox(height: 4),
              TextButton(
                style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(44, 48)),
                onPressed: () => openAiAccess(d),
                child: const Text('What AI may read and change'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text("Don't send")),
          TextButton(onPressed: () => Navigator.pop(d, true), child: const Text('Send')),
        ],
      );
    },
  );
  if (yes != true) return false;
  await aiCompanyTold(settings);
  return true;
}
