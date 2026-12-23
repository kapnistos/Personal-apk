import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/sheet.dart';
import '../../core/snack.dart';
import '../../core/theme.dart';
import 'mail_text.dart';

/// The text of an email, with links that first show where they really go.
class MailBody extends StatefulWidget {
  const MailBody({super.key, required this.spans, required this.onWriteTo});
  final List<MailSpan> spans;

  /// Starts a new email to an address that was tapped.
  final void Function(String address) onWriteTo;

  @override
  State<MailBody> createState() => _MailBodyState();
}

class _MailBodyState extends State<MailBody> {
  final _taps = <TapGestureRecognizer>[];
  List<TextSpan> _pieces = const [];

  void _forget() {
    for (final t in _taps) {
      t.dispose();
    }
    _taps.clear();
  }

  void _build() {
    _forget();
    final accent = Palette.of(context).accent;
    _pieces = [
      for (final s in widget.spans)
        if (s.link == null)
          TextSpan(text: s.text)
        else
          TextSpan(
            text: s.text,
            style: TextStyle(color: accent, decoration: TextDecoration.underline, decorationColor: accent),
            recognizer: () {
              final tap = TapGestureRecognizer()..onTap = () => _ask(s);
              _taps.add(tap);
              return tap;
            }(),
          ),
    ];
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _build();
  }

  @override
  void didUpdateWidget(MailBody old) {
    super.didUpdateWidget(old);
    if (!identical(old.spans, widget.spans)) _build();
  }

  @override
  void dispose() {
    _forget();
    super.dispose();
  }

  Future<void> _ask(MailSpan s) async {
    final messenger = ScaffoldMessenger.of(context);
    final go = await showSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => MailLinkSheet(span: s),
    );
    if (go != true || !mounted) return;
    final link = s.link!;
    if (link.scheme == 'mailto') return widget.onWriteTo(mailtoAddress(link));
    var opened = false;
    try {
      opened = await launchUrl(link, mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (!opened) messenger.showOnly(const SnackBar(persist: false, content: Text('Could not open that link')));
  }

  @override
  Widget build(BuildContext context) =>
      SelectableText.rich(TextSpan(children: _pieces), style: const TextStyle(fontSize: 15.5, height: 1.55));
}

/// Shows the real address behind a link and asks what to do. Pops true to open it or write to it.
class MailLinkSheet extends StatelessWidget {
  const MailLinkSheet({super.key, required this.span});
  final MailSpan span;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final link = span.link!;
    final mail = link.scheme == 'mailto';
    final whole = mail ? mailtoAddress(link) : link.toString();
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(mail ? 'Write to this address?' : 'Open this link?', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            if (!mail) ...[
              // The site on its own: a long address can hide it behind words that look familiar.
              Text(link.host, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
            ],
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 160),
              child: SingleChildScrollView(
                child: SelectableText(
                  whole,
                  style: TextStyle(color: mail ? p.ink : p.muted, fontSize: mail ? 17 : 14, height: 1.4),
                ),
              ),
            ),
            if (linkLies(span)) ...[
              const SizedBox(height: 12),
              Text(
                mail
                    ? 'The email shows a different address: ${span.text.trim()}'
                    : 'The email shows a different site: ${span.text.trim()}',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: p.danger, height: 1.4),
              ),
            ],
            const SizedBox(height: 18),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 8,
              children: [
                TextButton(
                  onPressed: () async {
                    final messenger = ScaffoldMessenger.of(context);
                    Navigator.pop(context, false);
                    await Clipboard.setData(ClipboardData(text: whole));
                    messenger.showOnly(const SnackBar(persist: false, content: Text('Copied')));
                  },
                  child: const Text('Copy'),
                ),
                FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(mail ? 'Write' : 'Open')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
