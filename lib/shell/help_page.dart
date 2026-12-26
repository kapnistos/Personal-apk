import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/app_info.dart';
import '../core/brand.dart';
import '../core/build_switches.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/snack.dart';
import '../core/theme.dart';
import '../core/widgets.dart';
import 'automations_page.dart' show BackupPage;
import 'settings_page.dart' show PrivacyPage, SyncPage;
import 'tour_page.dart';

/// Settings, Help: what Ember does, how to keep your data safe and how to get in touch. [contact] is [supportEmail];
/// tests pass their own.
class HelpPage extends StatelessWidget {
  const HelpPage({super.key, this.contact = supportEmail});
  final String contact;

  Future<void> _write(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    // Only the version goes along, which a question about the app nearly always needs.
    final mail = Uri(
      scheme: 'mailto',
      path: contact,
      query: 'subject=${Uri.encodeComponent('$appName $appVersion (build $appBuild)')}',
    );
    var opened = false;
    try {
      opened = await launchUrl(mail);
    } catch (_) {}
    if (!opened) {
      messenger.showOnly(SnackBar(persist: false, content: Text('No mail app opened. Write to $contact')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    void open(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    Widget text(String title, String body) => ListTile(
      title: Text(title),
      subtitle: Text(body, style: TextStyle(color: p.muted, height: 1.4)),
    );
    Widget go(IconData icon, String title, String body, VoidCallback onTap) => Press(
      child: ListTile(
        leading: RowIcon(icon),
        title: Text(title),
        subtitle: Text(body, style: TextStyle(color: p.muted, height: 1.4)),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: onTap,
      ),
    );
    final parts = <Widget>[
      GroupSection(
        title: 'What $appName does',
        indent: 16,
        children: [
          Press(
            child: ListTile(
              title: const Text('Take the tour'),
              subtitle: Text(
                'What $appName can do, in a few short pages.',
                style: TextStyle(color: p.muted, height: 1.4),
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => open(Builder(builder: (page) => TourPage(onDone: () => Navigator.of(page).pop()))),
            ),
          ),
          text(
            'Your day',
            'Home shows what is coming up. Calendar and Lists hold your events, tasks, notes and shopping.',
          ),
          text(
            'Your money',
            hasBankLinks
                ? 'Add what you spend by hand, import a file from your bank, or link the bank itself.'
                : 'Add what you spend by hand, or import a file from your bank.',
          ),
          text('Everything else', 'Habits, alarms, weather, news and mail are under Apps & Spaces.'),
          text('Your own way', 'Choose what is on the bar and in the menu under Settings, Menu and bar.'),
          if (context.settings.aiEnabled)
            text(
              'The chat',
              'Ask about your own things or tell it what to add. You see each change before it is saved.',
            ),
        ],
      ),
      GroupSection(
        title: 'Keep your data safe',
        note: 'Your data is only on your devices. Without a backup nobody can bring it back when a device is lost.',
        children: [
          go(
            Icons.upload_rounded,
            'Back up',
            'Choose "Export everything" and keep the file somewhere else. "Import a file" brings it back.',
            () => open(const BackupPage()),
          ),
          go(
            Icons.sync_rounded,
            'Use it on two devices',
            'Your phone and computer can stay the same through your own computer.',
            () => open(const SyncPage()),
          ),
          go(
            Icons.lock_outline_rounded,
            'Privacy',
            'Lock $appName with a PIN, hide amounts, or turn AI off.',
            () => open(const PrivacyPage()),
          ),
        ],
      ),
      if (contact.isNotEmpty)
        GroupSection(
          title: 'Get in touch',
          note: 'Only the version of $appName goes along with your message.',
          children: [go(Icons.mail_outline_rounded, 'Write to us', contact, () => _write(context))],
        ),
    ];
    return Scaffold(
      appBar: HubBar(title: const Text('Help')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          for (final (i, part) in parts.indexed)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 22),
              child: ContentWidth(child: part),
            ),
        ],
      ),
    );
  }
}
