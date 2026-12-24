import 'package:flutter/material.dart';

import '../core/reminders.dart';
import '../core/settings.dart';
import '../core/theme.dart';

/// Says so when the phone would keep a reminder or alarm from coming, with a button that puts it right. Nothing at all
/// when all is well. Looks again when Ember comes back, for example from the phone's settings.
class ReminderTroubleCard extends StatefulWidget {
  const ReminderTroubleCard({super.key, this.alarms = false, this.padding = EdgeInsets.zero, this.check});

  /// Only what matters to alarms.
  final bool alarms;
  final EdgeInsetsGeometry padding;

  /// For tests: what is wrong.
  final Future<ReminderTrouble?> Function()? check;

  @override
  State<ReminderTroubleCard> createState() => _ReminderTroubleCardState();
}

class _ReminderTroubleCardState extends State<ReminderTroubleCard> {
  late final AppLifecycleListener _life = AppLifecycleListener(onResume: _look);
  ReminderTrouble? _trouble;

  @override
  void initState() {
    super.initState();
    _life;
    _look();
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _look() async {
    ReminderTrouble? t;
    try {
      t = await (widget.check ?? Reminders.instance.trouble)();
    } catch (_) {
      // Not known is not a warning.
    }
    if (widget.alarms && t == ReminderTrouble.remindersOff) t = null;
    if (mounted && t != _trouble) setState(() => _trouble = t);
  }

  @override
  Widget build(BuildContext context) {
    final t = _trouble;
    if (t == null) return const SizedBox.shrink();
    final p = Palette.of(context);
    return Padding(
      padding: widget.padding,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
        decoration: BoxDecoration(
          color: p.raised,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: p.line),
        ),
        child: Row(
          children: [
            Icon(Icons.notifications_off_outlined, size: 20, color: p.danger),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(t.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(t.text, style: TextStyle(color: p.muted, fontSize: 13.5)),
                ],
              ),
            ),
            TextButton(
              onPressed: () async {
                final db = context.db;
                await Reminders.instance.fix(t, db);
                await _look();
              },
              child: Text(t.action),
            ),
          ],
        ),
      ),
    );
  }
}
