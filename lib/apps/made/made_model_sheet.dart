import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../ai/ai_service.dart';
import '../ai/ai_settings_sheet.dart';
import '../ai/ai_widgets.dart';
import 'made_builder.dart';

/// What builds apps, in words: "Claude Sonnet", "Muse Ember".
String madeModelName(AppSettings s) {
  final ai = AiSetup(s), c = madeModelChoice(s);
  if (c == null) return ai.modelName;
  if (c.planAlias != null) return aiModelById('anthropic.${c.planAlias}').name;
  return c.modelId != null ? ai.openRouterName(c.modelId!) : c.model!.name;
}

/// The model that builds apps; tapping it lets the owner pick another.
class MadeModelRow extends StatelessWidget {
  const MadeModelRow({super.key, required this.settings});
  final AppSettings settings;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final own = (settings.raw(madeModelKey) ?? '').isNotEmpty;
    return Semantics(
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => showSheet<void>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.9),
          builder: (_) => MadeModelSheet(settings: settings),
        ),
        child: Pressable(
          scale: 0.98,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(madeModelName(settings), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 2),
                      Text(
                        own ? 'Builds and changes your apps' : 'Picked by Ember',
                        style: TextStyle(color: p.muted, fontSize: 13.5, height: 1.35),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, color: p.muted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class MadeModelSheet extends StatefulWidget {
  const MadeModelSheet({super.key, required this.settings});
  final AppSettings settings;

  @override
  State<MadeModelSheet> createState() => _MadeModelSheetState();
}

class _MadeModelSheetState extends State<MadeModelSheet> {
  static const _ember = 'meta.ember', _emberByRouter = 'meta/muse-ember';
  final _key = TextEditingController();

  /// Muse Ember was picked, but there is no key it can use yet.
  bool _needsKey = false;
  bool _busy = false;
  String? _wrong;

  AppSettings get _s => widget.settings;
  String get _own => _s.raw(madeModelKey)?.trim() ?? '';

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _pick(String v) async {
    await _s.setRaw(madeModelKey, v);
    if (mounted) setState(() => _needsKey = false);
  }

  /// Either key will do: Meta's own, or OpenRouter's.
  Future<void> _pickEmber() async {
    final ai = AiSetup(_s);
    if ((await ai.keyFor(AiProvider.meta)).isNotEmpty) return _pick(_ember);
    if ((await ai.keyFor(AiProvider.openrouter)).isNotEmpty) return _pick(_emberByRouter);
    if (mounted) setState(() => _needsKey = true);
  }

  Future<void> _save() async {
    final key = _key.text.trim();
    final p = providersForKey(key).firstOrNull;
    if (p != AiProvider.meta && p != AiProvider.openrouter) {
      setState(
        () => _wrong = key.isEmpty
            ? 'Copy your key first, then paste it here.'
            : 'That is not a key from Meta or OpenRouter. Theirs start with LLM_ and sk-or-.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _wrong = null;
    });
    final ai = AiSetup(_s);
    try {
      await ai.testKey(p!, key);
      // Only kept, not switched to: the chat goes on with its own AI.
      await ai.saveKey(p, key);
      _key.clear();
      await _pick(p == AiProvider.meta ? _ember : _emberByRouter);
    } on AiException catch (e) {
      _wrong = e.message;
    } finally {
      ai.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
    if (!mounted) return;
    if (text.isNotEmpty) _key.text = text;
    await _save();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return ListenableBuilder(
      listenable: _s,
      builder: (context, _) {
        final own = _own;
        final ember = own == _ember || own == _emberByRouter;
        final other = own.contains('/') && !ember;
        return Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            child: ContentWidth(
              maxWidth: 560,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Building apps', style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 4),
                  Text(
                    'Which AI builds and changes your apps. The chat keeps its own.',
                    style: TextStyle(color: p.muted, height: 1.4),
                  ),
                  const SizedBox(height: 12),
                  AiCheckRow(
                    title: 'Automatic',
                    subtitle: 'Ember picks one that goes with your chat',
                    selected: own.isEmpty && !_needsKey,
                    onTap: () => _pick(''),
                  ),
                  AiCheckRow(
                    title: 'Muse Ember',
                    subtitle: 'The fastest. Costs less than a cent for most apps',
                    selected: ember || _needsKey,
                    onTap: _pickEmber,
                  ),
                  if (_needsKey) ...[
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _key,
                            obscureText: true,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: const InputDecoration(hintText: 'Key from Meta or OpenRouter'),
                            onSubmitted: (_) => _save(),
                          ),
                        ),
                        const SizedBox(width: 8),
                        AiPill(label: 'Paste', filled: true, busy: _busy, onTap: _paste),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 8, bottom: 8),
                      child: Text(
                        _wrong ?? 'Get one at dev.meta.ai or openrouter.ai. It stays in this device\'s secure storage.',
                        style: TextStyle(color: _wrong == null ? p.muted : p.danger, fontSize: 13, height: 1.4),
                      ),
                    ),
                  ],
                  AiCheckRow(
                    title: 'Claude Sonnet',
                    subtitle: 'Careful work, on your Claude plan',
                    selected: own == 'sonnet',
                    onTap: () => _pick('sonnet'),
                  ),
                  AiCheckRow(
                    title: 'Claude Opus',
                    subtitle: 'For the hardest apps, on your Claude plan. Slower',
                    selected: own == 'opus',
                    onTap: () => _pick('opus'),
                  ),
                  AiCheckRow(
                    title: other ? AiSetup(_s).openRouterName(own) : 'Another model',
                    subtitle: other ? 'Through OpenRouter. Tap to change' : 'Any model on OpenRouter',
                    selected: other,
                    onTap: () => showSheet<void>(
                      context: context,
                      isScrollControlled: true,
                      useSafeArea: true,
                      builder: (_) => OpenRouterModelSheet(settings: _s, chosen: own, onPick: _pick),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
