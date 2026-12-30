import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/ai_access.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../claude/claude_bridge.dart';
import 'agent_activity.dart';
import 'ai_provider_note.dart';
import 'ai_service.dart';
import 'ai_widgets.dart';

IconData _icon(String area) => switch (area) {
  'mail' => Icons.mail_outline_rounded,
  'money' => Icons.account_balance_wallet_outlined,
  'calendar' => Icons.event_outlined,
  'tasks' => Icons.check_circle_outline_rounded,
  'notes' => Icons.sticky_note_2_outlined,
  'shopping' => Icons.shopping_basket_outlined,
  'spaces' => Icons.folder_outlined,
  'weather' => Icons.wb_sunny_outlined,
  'clock' => Icons.alarm_rounded,
  'airpods' => Icons.headphones_rounded,
  'apps' => Icons.widgets_outlined,
  _ => Icons.power_outlined,
};

String _levelName(AiArea a, AiLevel l) => switch (l) {
  AiLevel.off => 'Off',
  AiLevel.read => 'Read',
  AiLevel.change => a.changing!,
};

const _presets = [
  (AiPreset.private, 'Private', 'AI reads nothing. You can still ask it general questions.'),
  (AiPreset.readOnly, 'Read only', 'It answers from what you have in Ember, except mail, and changes nothing.'),
  (AiPreset.everything, 'Everything', 'It also prepares changes for you. Mail only if you say so in the next step.'),
];

/// Where what the AI reads goes, in one sentence.
String aiAccessGoesTo(AppSettings s) {
  final ai = AiSetup(s);
  final who = ai.useMastra
      ? 'the AI provider set up on your computer'
      : ai.useApi
      ? 'the AI provider you picked (${ai.model.provider.label})'
      : 'the AI provider you picked (Anthropic, with your Claude plan)';
  return 'What AI reads is sent to $who.';
}

/// What a glance needs to know: "Mail is off", "4 parts are off".
String aiAccessLine(AiAccess access) {
  final off = access.off;
  if (off.isEmpty) return 'AI can use everything';
  if (off.length == aiAreas.length) return 'Private: AI reads nothing';
  return off.length <= 2
      ? '${off.map((a) => a.title).join(' and ')} ${off.length == 1 ? 'is' : 'are'} off'
      : '${off.length} parts are off';
}

/// Opens the page with every part of Ember, at [area] when given.
Future<void> openAiAccess(BuildContext context, {String? area}) =>
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(builder: (_) => AiAccessPage(area: area)));

/// The row in AI settings and on Ember's page that leads to [AiAccessPage].
class AiAccessRow extends StatelessWidget {
  const AiAccessRow({super.key, this.inset = 0});

  /// Room at the sides, for a row on a card.
  final double inset;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.symmetric(horizontal: inset),
    leading: const RowIcon(Icons.shield_outlined),
    title: const Text('What AI may use'),
    subtitle: Text(aiAccessLine(aiAccessOf(context.settings))),
    trailing: const Icon(Icons.chevron_right_rounded),
    onTap: () => openAiAccess(context),
  );
}

/// Asks before mail is opened to the AI. True for yes, false for no, null when it was closed.
Future<bool?> confirmAiMail(BuildContext context, {String no = 'Not now'}) => showDialog<bool>(
  context: context,
  builder: (d) => AlertDialog(
    title: const Text('Let AI read your mail?'),
    content: const SingleChildScrollView(
      child: Text(
        'When a question needs it, AI looks in your inbox and opens emails. Their text goes to your AI provider, also '
        'what other people wrote to you. Answers about mail stay in your chat history. AI can never send, delete, move '
        'or mark mail.',
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(d, false), child: Text(no)),
      TextButton(onPressed: () => Navigator.pop(d, true), child: const Text('Let it read mail')),
    ],
  ),
);

/// Applies [preset], after asking about mail by itself. False when that question was closed: then nothing changed.
Future<bool> _choose(BuildContext context, AiPreset preset) async {
  final settings = context.settingsOnce;
  var mail = false;
  if (preset == AiPreset.everything) {
    final yes = await confirmAiMail(context, no: 'Everything but mail');
    if (yes == null) return false;
    mail = yes;
  }
  HapticFeedback.selectionClick();
  await applyAiPreset(settings, preset, mail: mail);
  return true;
}

/// Every part of Ember with how far the AI may go there.
class AiAccessPage extends StatefulWidget {
  const AiAccessPage({super.key, this.area});

  /// The part to show at once.
  final String? area;

  @override
  State<AiAccessPage> createState() => _AiAccessPageState();
}

class _AiAccessPageState extends State<AiAccessPage> {
  final _target = GlobalKey();

  @override
  void initState() {
    super.initState();
    if (widget.area == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final at = _target.currentContext;
      if (at != null) Scrollable.ensureVisible(at, alignment: 0.3);
    });
  }

  Future<void> _set(AiArea a, AiLevel level) async {
    final settings = context.settingsOnce;
    if (a.id == 'mail' && level != AiLevel.off && !aiAccessOf(settings).reads('mail')) {
      if (await confirmAiMail(context) != true) return;
    }
    HapticFeedback.selectionClick();
    await setAiLevel(settings, a.id, level);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final settings = context.settings;
    final access = aiAccessOf(settings);
    final small = TextStyle(fontSize: 13.5, height: 1.4, color: p.muted);
    return Scaffold(
      appBar: HubBar(title: const Text('What AI may use')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
        child: ContentWidth(
          maxWidth: 640,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(aiAccessGoesTo(settings), style: TextStyle(fontSize: 15.5, height: 1.4, color: p.ink)),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final (preset, title, _) in _presets)
                    AiPill(
                      label: title,
                      filled:
                          access == AiAccess.preset(preset) ||
                          (preset != AiPreset.private && access == AiAccess.preset(preset, mail: true)),
                      onTap: () => _choose(context, preset),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              GroupSection(
                title: '',
                indent: 16,
                children: [
                  for (final a in aiAreas)
                    Container(
                      key: a.id == widget.area ? _target : null,
                      color: a.id == widget.area ? p.fill : null,
                      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              RowIcon(_icon(a.id)),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      a.title,
                                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: p.ink),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(a.covers, style: small),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          // Pills that go to a next line: at large text three in a row do not fit a phone.
                          Wrap(
                            key: ValueKey('ai-access-${a.id}'),
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final l in a.levels)
                                Semantics(
                                  selected: access.of(a.id) == l,
                                  child: AiPill(
                                    label: _levelName(a, l),
                                    filled: access.of(a.id) == l,
                                    onTap: () => _set(a, l),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              for (final line in const [
                'Every change is shown on a card first. In the talk panel, simple new things are added at once.',
                'Answers about your mail stay in the chat history on this device and in its backups.',
                'When you switch something off, what was said in chats before is no longer sent to AI either.',
                'Your first name, currency and what you type or say yourself always go along with a question.',
                'These choices are for this device only.',
              ])
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                  child: Text(line, style: small),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The choice a new install gets with its first question. Closing it keeps everything off.
Future<void> offerAiAccess(BuildContext context) async {
  final settings = context.settingsOnce;
  await showSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheet) => SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      child: ContentWidth(
        maxWidth: 560,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('What may AI read?', style: Theme.of(sheet).textTheme.titleLarge),
            const SizedBox(height: 6),
            Text(
              '${AiCompany.of(settings).sentence} Nothing else in Ember is read until you choose.',
              style: TextStyle(color: Palette.of(sheet).muted, height: 1.4),
            ),
            const SizedBox(height: 8),
            for (final (preset, title, what) in _presets)
              AiCheckRow(
                title: title,
                subtitle: what,
                selected: false,
                onTap: () async {
                  if (await _choose(sheet, preset) && sheet.mounted) Navigator.pop(sheet);
                },
              ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: AiPill(
                label: 'Choose for each part',
                icon: Icons.tune_rounded,
                onTap: () async {
                  await openAiAccess(sheet);
                  if (sheet.mounted && aiAccessChosen(settings)) Navigator.pop(sheet);
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );
  if (!aiAccessChosen(settings)) await settings.setRaw(aiAccessAskedKey, 'on', quiet: true);
}

/// Whether [what] (such as "this note") may go to Claude after a tap on its button. With [area] switched off it asks for
/// this one time. Who never chose anything keeps the button as it always was.
Future<bool> mayHandOver(BuildContext context, String area, String what) async {
  final settings = context.settingsOnce;
  if (aiAccessOf(settings).reads(area)) return true;
  if ((settings.raw(aiAccessKey) ?? '').isEmpty && aiAccessChosen(settings)) return true;
  final title = aiAreaById(area)!.title;
  return await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text('$title is off for AI'),
          content: Text('Send $what to Claude this one time? The switch stays off.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(d, true), child: const Text('Send this one')),
          ],
        ),
      ) ??
      false;
}

/// Opens Claude with [prompt], which holds [what] from [area], when [mayHandOver] says so.
Future<void> handOver(BuildContext context, String area, String what, String prompt) async {
  if (await mayHandOver(context, area, what) && context.mounted) await ClaudeBridge.ask(context, prompt);
}
