import 'package:flutter/material.dart';

import '../core/backup_health.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import 'automations_page.dart';

/// A calm note at the top of Settings when this device hasn't backed up in two weeks. "Not now" quiets it for a week.
class BackupReminderCard extends StatefulWidget {
  const BackupReminderCard({super.key});

  @override
  State<BackupReminderCard> createState() => _BackupReminderCardState();
}

class _BackupReminderCardState extends State<BackupReminderCard> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    noteBackupSince(context.settingsOnce);
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: backupHealthChanged,
    builder: (context, _, _) {
      final s = context.settingsOnce;
      if (!backupReminderDue(s)) return const SizedBox.shrink();
      final p = Palette.of(context);
      final never = lastBackup(s) == null;
      return Padding(
        padding: const EdgeInsets.only(bottom: 22),
        child: GroupCard(
          key: const ValueKey('backup-reminder'),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    never ? 'No backup yet' : 'Last backup: ${lastBackupLabel(s)}',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'A copy off this device keeps your notes, tasks and money safe if it gets lost.',
                    style: TextStyle(color: p.muted, height: 1.4),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      FilledButton(
                        onPressed: () =>
                            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const BackupPage())),
                        child: const Text('Back up now'),
                      ),
                      const SizedBox(width: 8),
                      TextButton(onPressed: () => snoozeBackupReminder(s), child: const Text('Not now')),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}

/// "Last backup: 3 days ago", at the top of Backup and export.
class LastBackupSection extends StatelessWidget {
  const LastBackupSection({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: backupHealthChanged,
    builder: (context, _, _) {
      final s = context.settingsOnce;
      final where = lastBackupWhere(s);
      return GroupCard(
        indent: 68,
        children: [
          ListTile(
            leading: const RowIcon(Icons.event_available_outlined),
            title: Text('Last backup: ${lastBackupLabel(s)}'),
            subtitle: Text(
              where.isEmpty ? 'Export a file or connect Google Drive to keep a copy off this device' : where,
              style: TextStyle(color: Palette.of(context).muted),
            ),
          ),
        ],
      );
    },
  );
}
