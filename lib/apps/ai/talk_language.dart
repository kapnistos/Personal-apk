import 'package:flutter/material.dart';

import '../../core/settings.dart';
import '../../core/sheet.dart';
import 'ai_widgets.dart';

/// What the talk panel listens for: 'en' (also when never chosen), 'el', 'nl' or 'phone'.
const talkLanguageKey = 'ai.talk.language';

enum TalkLanguage {
  english('en', 'English', 'en-US'),
  greek('el', 'Greek', 'el-GR'),
  dutch('nl', 'Dutch', 'nl-NL'),

  /// Whatever the phone itself is set to.
  phone('phone', "The phone's language", null);

  const TalkLanguage(this.id, this.label, this.code);
  final String id;
  final String label;

  /// For the phone's speech recognition.
  final String? code;

  static TalkLanguage of(AppSettings s) {
    final id = s.raw(talkLanguageKey);
    return values.firstWhere((l) => l.id == id, orElse: () => english);
  }

  /// Why listening failed with Android's error [code], when it is this language: 12 it does not know, 13 it still has to
  /// download.
  String? problem(int? error) => switch (error) {
    12 => 'Your phone cannot type ${this == phone ? 'its own language' : label} from speech. Pick another language.',
    13 =>
      '${this == phone ? 'Your language' : label} is not on your phone yet. Add it in Android\'s voice typing '
          'settings, or pick another language.',
    _ => null,
  };
}

/// The four choices, for AI settings and the panel's own sheet.
class TalkLanguageRows extends StatelessWidget {
  const TalkLanguageRows({super.key, required this.settings, this.onPicked});
  final AppSettings settings;
  final VoidCallback? onPicked;

  @override
  Widget build(BuildContext context) {
    final now = TalkLanguage.of(settings);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final l in TalkLanguage.values)
          AiCheckRow(
            title: l.label,
            selected: l == now,
            onTap: () async {
              await settings.setRaw(talkLanguageKey, l.id);
              onPicked?.call();
            },
          ),
      ],
    );
  }
}

Future<void> pickTalkLanguage(BuildContext context) {
  final settings = context.settingsOnce;
  return showSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheet) => SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('I speak', style: Theme.of(sheet).textTheme.titleLarge),
          const SizedBox(height: 8),
          TalkLanguageRows(settings: settings, onPicked: () => sheet.mounted ? Navigator.pop(sheet) : null),
        ],
      ),
    ),
  );
}
