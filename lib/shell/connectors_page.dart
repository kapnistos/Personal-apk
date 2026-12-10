import 'package:flutter/material.dart';

import '../apps/ai/ai_settings_sheet.dart' show showAiSettings;
import '../apps/connect/connect_pages.dart' show ConnectedApps;
import '../apps/mail/account_setup.dart' show MailAccountsPage;
import '../apps/wallet/connections_page.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/widgets.dart';
import 'me_page.dart' show SyncSection;

/// Everything Ember is linked to, in one list: other apps, banks and the broker, mailboxes, the AI and your
/// other devices. Each row opens the page where that link already lives.
class ConnectorsPage extends StatelessWidget {
  const ConnectorsPage({super.key});

  @override
  Widget build(BuildContext context) {
    void push(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    Widget row(IconData icon, String title, String subtitle, VoidCallback onTap) => Press(
      child: ListTile(
        leading: RowIcon(icon),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: onTap,
      ),
    );
    return Scaffold(
      appBar: HubBar(title: const Text('Connections')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
        children: [
          const ContentWidth(child: ConnectedApps()),
          ContentWidth(
            child: GroupSection(
              title: 'Built in',
              children: [
                row(
                  Icons.account_balance_outlined,
                  'Banks and broker',
                  'Bank links, Trading 212, sync log',
                  () => push(const ConnectionsPage()),
                ),
                row(Icons.mail_outline_rounded, 'Mail', 'Your mailboxes', () => push(const MailAccountsPage())),
                if (context.settings.aiEnabled)
                  row(
                    Icons.auto_awesome_outlined,
                    'AI',
                    'Ember agent or your own API key',
                    () => showAiSettings(context),
                  ),
                row(
                  Icons.devices_outlined,
                  'Your devices',
                  'Sync between your phone and laptop',
                  () => push(const _DevicesPage()),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DevicesPage extends StatelessWidget {
  const _DevicesPage();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: HubBar(title: const Text('Your devices')),
    body: ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
      children: const [ContentWidth(child: SyncSection())],
    ),
  );
}
