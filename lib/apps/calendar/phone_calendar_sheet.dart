import 'package:flutter/material.dart';

import '../../core/db/database.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import 'calendar_sheets.dart';
import 'phone_calendars.dart';

/// Which of the phone's own calendars (Google, Outlook) show in Ember.
Future<void> showPhoneCalendars(BuildContext context) =>
    showSheet<void>(context: context, isScrollControlled: true, builder: (_) => const _PhoneCalendarSheet());

class _PhoneCalendarSheet extends StatefulWidget {
  const _PhoneCalendarSheet();

  @override
  State<_PhoneCalendarSheet> createState() => _PhoneCalendarSheetState();
}

class _PhoneCalendarSheetState extends State<_PhoneCalendarSheet> {
  final _phone = PhoneCalendars.instance!;
  late var _all = _load();

  /// Being added or taken out right now.
  final _busy = <int>{};

  /// Null without permission.
  Future<List<PhoneCalendar>?> _load() async {
    final store = _phone.store;
    return await store.ask() ? store.calendars() : null;
  }

  Future<void> _set(PhoneCalendar c, Calendar? mine, bool on) async {
    setState(() => _busy.add(c.id));
    try {
      on ? await _phone.add(c) : await _phone.db.deleteCalendar(mine!.id);
    } finally {
      if (mounted) setState(() => _busy.remove(c.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget note(String s) => Padding(
      padding: const EdgeInsets.fromLTRB(8, 10, 8, 0),
      child: Text(s, style: TextStyle(color: p.muted, fontSize: 13, height: 1.35)),
    );
    return WatchBuilder<List<Calendar>>(
      watch: () => context.db.watchCalendars(),
      builder: (context, mine) => FutureBuilder(
        future: _all,
        builder: (context, snap) {
          final all = snap.data;
          final accounts = <String, List<PhoneCalendar>>{};
          for (final c in all ?? const <PhoneCalendar>[]) {
            (accounts[c.account] ??= []).add(c);
          }
          Calendar? own(PhoneCalendar c) => (mine.data ?? const <Calendar>[]).where((m) {
            final link = PhoneCalendar.read(m.phone);
            return link?.id == c.id && link?.account == c.account;
          }).firstOrNull;
          return CalendarSheet(
            title: 'Calendars on this phone',
            children: [
              if (snap.connectionState != ConnectionState.done)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 28),
                  child: Center(child: CircularProgressIndicator(strokeWidth: 2.6)),
                )
              else if (all == null) ...[
                note(
                  'Ember needs your permission to show these calendars. If Android does not ask, allow Calendar for '
                  'Ember in the phone settings.',
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(onPressed: () => setState(() => _all = _load()), child: const Text('Allow')),
                ),
              ] else if (all.isEmpty)
                note('There are no calendars on this phone yet. Add a Google or Outlook account in the phone settings.')
              else ...[
                for (final MapEntry(key: account, value: list) in accounts.entries)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: GroupSection(
                      title: account,
                      indent: 56,
                      children: [
                        for (final c in list)
                          SwitchListTile(
                            secondary: Dot(Color(c.color), size: 16),
                            title: Text(c.name),
                            subtitle: c.write ? null : const Text('To look at'),
                            value: own(c) != null,
                            onChanged: _busy.contains(c.id) ? null : (on) => _set(c, own(c), on),
                          ),
                      ],
                    ),
                  ),
                note(
                  'What you add or change in Ember also changes there, and the other way round. Your phone\'s calendar '
                  'app gives the alerts for these, so nothing rings twice.',
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
