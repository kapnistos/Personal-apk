import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_info.dart';
import '../../core/brand.dart';
import '../../core/sheet.dart';
import '../../core/snack.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'ai_widgets.dart';

/// Most characters of the question and of the answer in a report: a mail app takes only so much from another app.
const reportQuote = 1200;

String _short(String s) {
  final t = s.trim();
  return t.characters.length <= reportQuote ? t : '${t.characters.take(reportQuote)}… (shortened)';
}

/// The whole email, exactly as the mail app gets it. The conversation is in it only with [question] and [answer].
({String subject, String body}) answerReport({
  required String reason,
  required String said,
  String? model,
  String? question,
  String? answer,
}) => (
  subject: '$appName: report of an AI answer',
  body: [
    'What is wrong: $reason',
    if (said.trim().isNotEmpty) said.trim(),
    ['$appName $appVersion (build $appBuild)', if ((model ?? '').isNotEmpty) 'AI model: $model'].join('\n'),
    if (question != null) 'My question:\n${_short(question)}',
    if (answer != null) 'The answer:\n${_short(answer)}',
  ].join('\n\n'),
);

/// "Report this answer": what is wrong, what would be sent, and the email to [contact] ready in the mail app.
Future<void> reportAnswer(
  BuildContext context, {
  required String contact,
  required String question,
  required String answer,
  String? model,
}) => showSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => ScaffoldMessenger(
    child: _ReportSheet(contact: contact, question: question, answer: answer, model: model),
  ),
);

class _ReportSheet extends StatefulWidget {
  const _ReportSheet({required this.contact, required this.question, required this.answer, this.model});
  final String contact;
  final String question;
  final String answer;
  final String? model;

  @override
  State<_ReportSheet> createState() => _ReportSheetState();
}

class _ReportSheetState extends State<_ReportSheet> {
  static const _reasons = ['Offensive', 'Not true', 'Something else'];
  final _said = TextEditingController();
  String _reason = _reasons.first;
  bool _withChat = false;

  /// Said here and not in a message below, which the sheet would cover.
  String? _problem;

  @override
  void dispose() {
    _said.dispose();
    super.dispose();
  }

  ({String subject, String body}) get _mail => answerReport(
    reason: _reason,
    said: _said.text,
    model: widget.model,
    question: _withChat ? widget.question : null,
    answer: _withChat ? widget.answer : null,
  );

  Future<void> _open() async {
    final m = _mail;
    var opened = false;
    try {
      opened = await launchUrl(
        Uri(
          scheme: 'mailto',
          path: widget.contact,
          query:
              'subject=${Uri.encodeComponent(m.subject)}'
              '&body=${Uri.encodeComponent(m.body.replaceAll('\n', '\r\n'))}',
        ),
      );
    } catch (_) {}
    if (!mounted) return;
    if (opened) {
      Navigator.pop(context);
    } else {
      setState(() => _problem = 'No mail app opened. Copy the text and send it to ${widget.contact}.');
    }
  }

  Future<void> _copy() async {
    final m = _mail;
    final messenger = ScaffoldMessenger.maybeOf(Navigator.of(context).context);
    await Clipboard.setData(ClipboardData(text: 'To: ${widget.contact}\nSubject: ${m.subject}\n\n${m.body}'));
    if (!mounted) return;
    Navigator.pop(context);
    messenger?.showOnly(const SnackBar(persist: false, content: Text('Report copied')));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final muted = TextStyle(color: p.muted, height: 1.4);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: ContentWidth(
          maxWidth: 560,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(header: true, child: Text('Report this answer', style: Theme.of(context).textTheme.titleLarge)),
              const SizedBox(height: 6),
              Text('This writes an email to the makers of $appName. You send it yourself.', style: muted),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final r in _reasons)
                    Semantics(
                      selected: r == _reason,
                      child: AiPill(label: r, filled: r == _reason, onTap: () => setState(() => _reason = r)),
                    ),
                ],
              ),
              const AiLabel('What is wrong with it?'),
              TextField(
                key: const ValueKey('report-said'),
                controller: _said,
                minLines: 2,
                maxLines: 6,
                maxLength: 1000,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(hintText: 'In your own words', hintMaxLines: 2),
                onChanged: (_) => setState(() {}),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Add my question and this answer'),
                subtitle: Text('Left out unless you turn this on', style: muted),
                value: _withChat,
                onChanged: (v) => setState(() => _withChat = v),
              ),
              const AiLabel('This is all that is sent'),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(14)),
                child: ListenableBuilder(
                  listenable: _said,
                  builder: (context, _) {
                    final m = _mail;
                    return Text(
                      'To: ${widget.contact}\nSubject: ${m.subject}\n\n${m.body}',
                      key: const ValueKey('report-preview'),
                      style: TextStyle(fontSize: 14, height: 1.4, color: p.ink),
                    );
                  },
                ),
              ),
              if (_problem != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(_problem!, style: TextStyle(color: p.danger, height: 1.4)),
                  ),
                ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  AiPill(label: 'Open in mail app', filled: true, onTap: _open),
                  AiPill(label: 'Copy text', onTap: _copy),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
