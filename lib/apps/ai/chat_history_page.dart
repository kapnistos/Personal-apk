import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/fold.dart';
import '../../core/format.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'ai_widgets.dart';
import 'chat_actions.dart';
import 'chat_memory.dart';

/// What the history list hands back: the mode, and the conversation to open (null for a new chat).
class ChatPick {
  const ChatPick(this.agent, this.id);
  final bool agent;
  final String? id;
}

/// Every saved Ember agent conversation, newest first and grouped by day, with chats from the old
/// general Chat under Older chats. Tap to reopen; the menu renames or deletes (with Undo).
class ChatHistoryPage extends StatefulWidget {
  const ChatHistoryPage({super.key, this.agent = true});

  /// Kept for older callers; the list always shows agent chats first and older plain chats after.
  final bool agent;

  @override
  State<ChatHistoryPage> createState() => _ChatHistoryPageState();
}

class _ChatHistoryPageState extends State<ChatHistoryPage> {
  final _search = TextEditingController();
  String _query = '';

  /// What the chats say, read once while searching.
  final _said = <String, List<(String, String)>>{};

  ChatMemory get _memory => ChatMemory(context.settings);

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  static String _group(DateTime d, DateTime now) {
    final days = daysBetween(dateOnly(d), dateOnly(now));
    if (days <= 0) return 'Today';
    if (days == 1) return 'Yesterday';
    if (days < 7) return 'Previous 7 days';
    if (days < 30) return 'Previous 30 days';
    return d.year == now.year ? DateFormat.MMMM().format(d) : DateFormat.yMMMM().format(d);
  }

  Future<void> _menu(ChatSummary c) => showChatActions(
    context,
    c,
    changed: () {
      if (mounted) setState(() {});
    },
  );

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final now = DateTime.now();
    final all = _memory.list();
    final q = foldText(_query.trim());
    // By name, and by anything said in it; then the line shows where.
    final passages = <String, String>{};
    final shown = q.isEmpty
        ? all
        : all.where((c) {
            final said = _memory.passage(c.id, q, folded: _said);
            if (said != null) passages[c.id] = said;
            return said != null || foldText(c.name).contains(q);
          }).toList();
    // Agent chats first by day; the old general chats are kept, together at the end.
    final pins = _memory.pinnedIds();
    final pinned = [for (final id in pins) ...shown.where((c) => c.id == id)];
    final rest = shown.where((c) => !pins.contains(c.id));
    final ordered = [...pinned, ...rest.where((c) => c.agent), ...rest.where((c) => !c.agent)];
    final rows = <Widget>[];
    String? group;
    for (final c in ordered) {
      final g = pins.contains(c.id) ? 'Pinned' : (c.agent ? _group(c.updated, now) : 'Older chats');
      if (g != group) {
        group = g;
        rows.add(
          Padding(
            padding: EdgeInsets.fromLTRB(4, rows.isEmpty ? 4 : 20, 4, 4),
            child: Text(
              g,
              style: TextStyle(color: p.muted, fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
        );
      }
      rows.add(
        ChatRow(
          chat: c,
          passage: passages[c.id],
          onTap: () => Navigator.pop(context, ChatPick(c.agent, c.id)),
          onMore: () => _menu(c),
        ),
      );
    }
    return Scaffold(
      body: SafeArea(
        child: ContentWidth(
          maxWidth: 760,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                child: Row(
                  children: [
                    AiRoundButton(
                      icon: Icons.arrow_back_rounded,
                      tooltip: 'Back',
                      onTap: () => Navigator.of(context).maybePop(),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text('History', style: Theme.of(context).textTheme.headlineMedium),
                      ),
                    ),
                    AiPill(
                      label: 'New chat',
                      icon: Icons.edit_square,
                      filled: true,
                      onTap: () => Navigator.pop(context, const ChatPick(true, null)),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              if (all.length > 5)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: TextField(
                    controller: _search,
                    onChanged: (v) => setState(() => _query = v),
                    decoration: InputDecoration(
                      hintText: 'Search chats',
                      prefixIcon: const Icon(Icons.search_rounded),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Clear',
                              icon: const Icon(Icons.close_rounded),
                              onPressed: () => setState(() {
                                _search.clear();
                                _query = '';
                              }),
                            ),
                    ),
                  ),
                ),
              Expanded(
                child: shown.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(32),
                          child: Text(
                            q.isNotEmpty ? 'No chats match "$_query".' : 'No chats yet. They are saved here as you go.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: p.muted, fontSize: 15, height: 1.4),
                          ),
                        ),
                      )
                    : ListView(padding: const EdgeInsets.fromLTRB(12, 0, 12, 24), children: rows),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One saved conversation: its name, the last line and how many messages. Tokens and cost are in
/// AI settings, under Usage and cost.
class ChatRow extends StatelessWidget {
  const ChatRow({super.key, required this.chat, required this.onTap, this.onMore, this.passage});
  final ChatSummary chat;

  /// Where the searched words are said, in place of the last line.
  final String? passage;
  final VoidCallback onTap;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final when = relativeTime(chat.updated);
    final used = '${chat.messages} message${chat.messages == 1 ? '' : 's'}';
    return Semantics(
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onLongPress: onMore,
        child: Pressable(
          scale: 0.98,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              chat.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(when, style: TextStyle(color: p.muted, fontSize: 12.5)),
                        ],
                      ),
                      if ((passage ?? chat.preview).isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          passage ?? chat.preview,
                          maxLines: passage == null ? 1 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: p.muted, fontSize: 14),
                        ),
                      ],
                      const SizedBox(height: 2),
                      Text(used, style: TextStyle(color: p.muted, fontSize: 12)),
                    ],
                  ),
                ),
                if (onMore != null)
                  IconButton(
                    tooltip: 'More',
                    icon: Icon(Icons.more_horiz_rounded, color: p.muted),
                    onPressed: onMore,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Asks for a new name; owns its text field, so nothing is used after the dialog closes.
