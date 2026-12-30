import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/ai_access.dart';
import '../../core/brand.dart';
import '../../core/ember_mascot.dart';
import '../../core/format.dart';
import '../../core/glass.dart';
import '../../core/diagnostics.dart';
import '../../core/motion.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../../shell/attention_dot.dart';
import '../../shell/dashboard.dart' show homeGreetingKey;
import '../../shell/ember_sheet.dart';
import '../../shell/search_page.dart';
import '../../shell/shell.dart' show Shell, ShellTab;
import '../../shell/today_view.dart';
import '../../shell/wallet_inspector.dart';
import '../calendar/event_editor.dart' show openEventEditor;
import '../connect/connections.dart';
import '../connect/mcp_client.dart' show McpException;
import '../claude/claude_bridge.dart';
import '../lists/lists_page.dart';
import '../made/made_builder.dart' show MadeBuilds, MadeJob, MadeStage;
import '../made/made_page.dart' show madeStarted, newMadeApp, openMadeApp;
import '../mail/mail_page.dart' show openCompose;
import '../notes/notes_page.dart' show openNote;
import '../wallet/wallet_page.dart';
import 'ai_access_page.dart';
import 'ai_block_view.dart';
import 'ai_blocks.dart';
import 'agent_activity.dart';
import 'agent_cards.dart';
import 'ai_service.dart';
import 'ai_provider_note.dart';
import 'ai_settings_sheet.dart';
import 'ai_stream.dart';
import 'ai_usage.dart';
import 'ai_widgets.dart';
import 'chat_history_page.dart';
import 'chat_memory.dart';
import 'claude_code.dart' show ClaudeCodeRunner, ClaudePlanUnavailable;
import 'hub_agent.dart';
import 'mastra_agent.dart';
import 'hub_tools.dart';
import 'mail_for_ai.dart';
import 'report_answer.dart';
import 'talk_language.dart';
import 'voice_service.dart';

import 'package:hub/core/drafts.dart';
import 'package:hub/core/snack.dart';

/// Shown on a failed answer while Ember waits to resend the question. Only true while this page waits, so it is
/// never saved: a conversation saved or reopened says the plain [AiClient.noConnection] instead.
const _waitingText = "No connection. I'll send it as soon as you're back online.";

class _Turn {
  _Turn(
    this.role,
    this.text, {
    this.raw,
    this.error = false,
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.cost,
    this.model,
    this.tools = const [],
    this.actions = const [],
    this.blocks = const [],
    this.off = const {},
    this.undated = false,
    Map<int, String>? done,
    DateTime? at,
  }) : done = done ?? {},
       at = at ?? DateTime.now();
  final String role;
  final String text;

  /// The formatted answer, kept so scrolling and redraws do not parse the markdown again. [mdKey] says which
  /// look it was made for (text colour, size and code background), so a theme change makes a new one.
  TextSpan? md;
  Object? mdKey;

  /// What the model actually sent, kept for the next request.
  final String? raw;
  final bool error;
  final int inputTokens;
  final int outputTokens;
  final double? cost;
  final String? model;
  final List<String> tools;
  final List<AgentAction> actions;

  /// The laid-out answers the agent composed for this turn.
  final List<AgentBlock> blocks;
  final Map<int, String> done; // action index to 'added' or 'skipped'
  final DateTime at;

  /// Saved by a version that kept no time, so nobody knows how old it is.
  final bool undated;

  /// The parts of Ember this answer needed and that are switched off for the AI: each gets a button to its switch.
  final Set<String> off;

  /// Came in just now: its drawn parts rise into place once, not again when it scrolls by or is reopened.
  bool arriving = false;

  /// How to take back each card added in this session; not saved, so Undo goes once the chat closes.
  final undo = <int, Undo>{};

  /// Cards still waiting for a tap.
  List<int> get pending => [
    for (var i = 0; i < actions.length; i++)
      if (done[i] == null) i,
  ];

  SavedTurn get saved => SavedTurn(
    role,
    error && text == _waitingText ? AiClient.noConnection : text,
    raw: raw,
    error: error,
    inputTokens: inputTokens,
    outputTokens: outputTokens,
    cost: cost,
    model: model,
    tools: tools,
    actions: [for (final a in actions) a.toJson()],
    blocks: [for (final b in blocks) b.toJson()],
    done: done,
    off: off,
    at: undated ? null : at,
  );

  static _Turn restore(SavedTurn t) {
    // A card this version can no longer read is left out; what was done with the others must stay with them.
    final actions = <AgentAction>[];
    final done = <int, String>{};
    for (final (i, j) in t.actions.indexed) {
      final a = AgentAction.fromJson(j);
      if (a == null) continue;
      if (t.done[i] case final state?) done[actions.length] = state;
      actions.add(a);
    }
    return _restored(t, actions, done);
  }

  static _Turn _restored(SavedTurn t, List<AgentAction> actions, Map<int, String> done) => _Turn(
    t.role,
    // A build from before this fix could save the waiting promise; nothing waits after a reopen.
    t.error && t.text == _waitingText ? AiClient.noConnection : t.text,
    raw: t.raw,
    error: t.error,
    inputTokens: t.inputTokens,
    outputTokens: t.outputTokens,
    cost: t.cost,
    model: t.model,
    tools: t.tools,
    actions: actions,
    blocks: [for (final b in t.blocks) ?AgentBlock.fromJson(b)],
    done: done,
    off: t.off,
    undated: t.at == null,
    at: t.at,
  );
}

/// The AI tab, and the same chat when opened from elsewhere: the Ember agent, the conversation, and a
/// composer. Which AI answers (the Ember agent on your computer or your own API key) is picked in AI settings. Conversations are saved and listed under History;
/// the model chip opens AI settings.
class AiChatPage extends StatefulWidget {
  const AiChatPage({
    super.key,
    this.agent = true,
    this.initialText,
    this.inTab = false,
    this.museHome = false,
    this.onOpenTab,
    this.talk = false,
    this.onAsked,
    this.contact = supportEmail,
  });
  final bool agent;

  /// Where "Report this answer" writes to. While it is empty nobody would get it, so the button is not there.
  final String contact;

  /// Sent as the first message once the chat opens, e.g. from the quick-ask bar on Home.
  final String? initialText;

  /// Shown as the AI tab: no back button, and always the agent.
  final bool inTab;

  /// True when mounted as the primary Muse Chat-First home screen.
  final bool museHome;

  /// Callback to switch shell tabs from the inline Muse summary card / inspector.
  final ValueChanged<int>? onOpenTab;

  /// The talk panel (see talk_panel.dart): a new conversation to type or talk in. A pause sends what was said, and it adds
  /// simple new things ([addedByVoice]) without a tap.
  final bool talk;

  /// Called when something is asked or the microphone opens.
  final VoidCallback? onAsked;

  /// What the talk panel adds at once. Money, changes, deletions and other apps always wait for a tap.
  static const addedByVoice = {'note', 'task', 'event', 'shopping'};

  /// More cards than this in one answer wait for a tap: that is more likely misheard than meant.
  static const mostByVoice = 5;

  /// The mode the AI tab last showed: 'agent' or 'chat'. No longer read: the tab always opens the agent.
  static const modeKey = 'ai.mode';

  @override
  State<AiChatPage> createState() => _AiChatPageState();
}

/// The chat on Home, reachable from the side menu: New chat and Chats there act on it.
abstract final class HomeChat {
  static VoidCallback? newChat;
  static VoidCallback? history;

  /// Opens one saved conversation by its id, from the side menu or Ember's page.
  static void Function(String id)? open;
}

class _AiChatPageState extends State<AiChatPage> with WidgetsBindingObserver, ClaudeAnswerWatcher {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _turns = <_Turn>[];
  late bool _agent = widget.agent;
  bool _busy = false;
  bool _answerForAgent = false;
  bool _loaded = false;
  bool _showInspector = true;

  /// The open conversation; null until the first message of a new chat.
  Conversation? _conv;

  /// What the model is looking at right now, for the line under the conversation. Like [_live], it redraws that line
  /// alone and not the chat.
  final _activity = ValueNotifier<String?>(null);

  /// The answer being written, as it comes from the model. Empty while there are no words yet.
  final _live = ValueNotifier<String>('');

  /// Bumped by Stop, New chat and mode switches, so a late answer is dropped.
  int _gen = 0;
  AiSetup? _running;

  final _voice = VoiceService();
  bool _voiceActive = false;
  bool _voiceLocked = false;
  bool _voiceBusy = false;
  bool _voiceStarting = false;
  bool _voiceReleasedEarly = false;
  int _voiceSecs = 0;

  /// Ticks when only the message bar's voice line changes (the clock, the words heard so far), so recording
  /// redraws the bar alone instead of the whole chat with every message in it.
  final _voiceLine = ValueNotifier<int>(0);
  Timer? _voiceTimer;
  String _voiceLive = '';
  final ValueNotifier<Offset> _voiceDrag = ValueNotifier<Offset>(Offset.zero);

  /// Free dictation, WhatsApp-style: Android's recognizer listens in short rounds and stops by itself after a
  /// pause (or when its service drops, error 11). While the mic is held or locked, each round's words are kept
  /// here and the next round starts quietly, so a voice message only ends when the user lets go.
  String _voiceHeard = '';
  bool _voiceStopping = false;

  /// Started with the talk panel's mic: a pause after something was said sends it, and long silence stops listening.
  bool _handsFree = false;
  int _quietRounds = 0;
  bool _roundLive = false;
  DateTime _roundStartedAt = DateTime.now();
  int _fastFails = 0;
  Completer<void>? _voiceDone;

  /// Bumped on every start and cancel, so a late callback from an earlier voice message is ignored.
  int _voiceRun = 0;

  /// Everything heard so far in this voice message, including the words still being recognised.
  String get _voiceText => _joinWords(_voiceHeard, _voiceLive);

  static String _joinWords(String a, String b) {
    final x = a.trim(), y = b.trim();
    if (x.isEmpty) return y;
    if (y.isEmpty) return x;
    return '$x $y';
  }

  void _snack(String msg) {
    if (!mounted || msg.isEmpty) return;
    ScaffoldMessenger.of(context).showOnly(SnackBar(content: Text(msg)));
  }

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _live.addListener(_followLive);
    // Coming back to Ember is a good moment to see whether a waiting message can go now.
    _resumeCheck = AppLifecycleListener(
      onResume: () {
        if (_waiting == null) return;
        _resendTimer?.cancel();
        _resendTry = 0;
        unawaited(_checkConnection());
      },
    );
    _voice.onPartial = (text) {
      if (!mounted || !_voiceActive) return;
      _fastFails = 0;
      _voiceLive = text;
      _voiceLine.value++;
    };
    _voice.onFinal = (text) {
      if (!mounted || (!_voiceActive && !_voiceStopping)) return;
      // Android can end one round twice (results, then "no match"). Only the first end starts the next round; a
      // late final result still keeps its words.
      final again = !_roundLive && !_voiceStopping;
      if (again && (text.trim().isEmpty || _voiceHeard.trim().endsWith(text.trim()))) return;
      _roundLive = false;
      _fastFails = 0;
      // The final text replaces the round's partial text.
      final heard = _joinWords(_voiceHeard, text.trim().isEmpty ? _voiceLive : text);
      setState(() {
        _voiceHeard = heard;
        _voiceLive = '';
      });
      if (_voiceStopping) {
        _completeVoiceDone();
      } else if (!again) {
        _roundOver();
      }
    };
    _voice.onError = (msg, code) {
      if (!mounted || (!_voiceActive && !_voiceStopping)) return;
      // The round already ended (its results came first) and the next one is on its way: nothing to do.
      if (!_roundLive && !_voiceStopping && VoiceService.isRoundEnded(code)) return;
      _roundLive = false;
      final heard = _voiceText;
      setState(() {
        _voiceHeard = heard;
        _voiceLive = '';
      });
      if (_voiceStopping) {
        // Stopping often ends with "nothing matched" or "service disconnected": not worth a message.
        _completeVoiceDone();
        return;
      }
      if (VoiceService.isRoundEnded(code)) {
        _roundOver(code: code);
        return;
      }
      // A real problem (no permission, no network and no offline pack): stop, keep what was heard.
      _endVoiceUi();
      if (heard.isNotEmpty) _putInInput(heard);
      _snack((widget.talk ? TalkLanguage.of(context.settingsOnce).problem(code) : null) ?? msg);
    };
  }

  void _completeVoiceDone() {
    final c = _voiceDone;
    _voiceDone = null;
    if (c != null && !c.isCompleted) c.complete();
  }

  /// A listening round ended by itself, after a pause. Holding or locked, the next one starts; hands-free, what was
  /// said goes out now.
  void _roundOver({int? code}) {
    if (!_handsFree) {
      _nextRound(code: code);
    } else if (_voiceText.isNotEmpty) {
      _finishVoice();
    } else if (++_quietRounds >= 2) {
      _endVoiceUi();
      _snack("Didn't hear anything. Tap the mic to try again.");
    } else {
      _nextRound(code: code);
    }
  }

  /// The talk panel always types what it hears on the phone itself, in the language picked for it.
  String get _voiceKind => widget.talk ? 'device' : voiceMode(context.settingsOnce);
  String? get _voiceLanguage => widget.talk ? TalkLanguage.of(context.settingsOnce).code : null;

  /// Starts the next listening round while the user is still holding or has locked the mic.
  Future<void> _nextRound({int? code}) async {
    final run = _voiceRun;
    final quick = DateTime.now().difference(_roundStartedAt) < const Duration(milliseconds: 900);
    _fastFails = quick ? _fastFails + 1 : 0;
    if (_fastFails >= 5) {
      // The recognizer keeps failing straight away: stop instead of looping, keep what was heard.
      final heard = _voiceText;
      _endVoiceUi();
      if (heard.isNotEmpty) _putInInput(heard);
      _snack('Voice typing keeps stopping. Try again in a moment.');
      return;
    }
    // A busy or disconnected recognizer needs a moment before it can listen again.
    final wait = code == 8 || code == 11 || quick ? 350 : 60;
    await Future<void>.delayed(Duration(milliseconds: wait));
    if (!mounted || run != _voiceRun || !_voiceActive || _voiceStopping) return;
    try {
      _roundStartedAt = DateTime.now();
      _roundLive = true;
      await _voice.startDictation(language: _voiceLanguage);
    } on AiException catch (e) {
      _roundLive = false;
      if (!mounted || run != _voiceRun) return;
      final heard = _voiceText;
      _endVoiceUi();
      if (heard.isNotEmpty) _putInInput(heard);
      _snack(e.message);
    }
  }

  void _endVoiceUi() {
    _stopVoiceTimer();
    _voiceDrag.value = Offset.zero;
    _voice.level.value = 0;
    _voiceStopping = false;
    _handsFree = false;
    _roundLive = false;
    _completeVoiceDone();
    if (!mounted) return;
    setState(() {
      _voiceActive = false;
      _voiceLocked = false;
      _voiceBusy = false;
      _voiceLive = '';
      _voiceHeard = '';
    });
  }

  /// Puts words into the text field (after anything already typed) so nothing said is ever lost.
  void _putInInput(String words) {
    final prefix = _input.text.trim();
    _input.text = prefix.isEmpty ? words : '$prefix $words';
    _input.selection = TextSelection.collapsed(offset: _input.text.length);
  }

  void _stopVoiceTimer() {
    _voiceTimer?.cancel();
    _voiceTimer = null;
  }

  Future<void> _applyTranscript(String transcript, {bool forceSend = false}) async {
    final auto = forceSend || voiceAutoSend(context.settings);
    // A question that waited for the connection may have gone meanwhile; the words then wait in the field.
    if (auto && !_busy) {
      await _send(transcript);
      return;
    }
    _putInInput(transcript);
  }

  Future<void> _startVoice({bool locked = false, bool handsFree = false}) async {
    if (_busy || _voiceActive || _voiceBusy || _voiceStarting) return;
    final mode = _voiceKind;
    _handsFree = handsFree;
    _quietRounds = 0;
    _voiceStarting = true;
    _voiceReleasedEarly = false;
    _voiceDrag.value = Offset.zero;
    _voiceRun++;
    _voiceHeard = '';
    _voiceLive = '';
    _voiceStopping = false;
    _fastFails = 0;
    HapticFeedback.mediumImpact();
    try {
      if (mode == 'device') {
        _roundStartedAt = DateTime.now();
        _roundLive = true;
        await _voice.startDictation(language: _voiceLanguage);
      } else {
        await _voice.startRecording();
      }
      _voiceStarting = false;
      if (!mounted) {
        await _voice.cancel();
        return;
      }
      if (_voiceReleasedEarly && !locked) {
        _voiceReleasedEarly = false;
        await _voice.cancel();
        return;
      }
      _stopVoiceTimer();
      setState(() {
        _voiceActive = true;
        _voiceLocked = locked;
        _voiceSecs = 0;
        _voiceLive = '';
      });
      _voiceTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted && _voiceActive) {
          _voiceSecs++;
          _voiceLine.value++;
        }
      });
    } on AiException catch (e) {
      _voiceStarting = false;
      _roundLive = false;
      _snack(e.message);
    } catch (_) {
      _voiceStarting = false;
      _roundLive = false;
    }
  }

  void _lockVoice() {
    if (!_voiceActive || _voiceLocked) return;
    HapticFeedback.heavyImpact();
    _voiceDrag.value = Offset.zero;
    setState(() => _voiceLocked = true);
  }

  void _releaseVoice() {
    if (_voiceStarting) {
      _voiceReleasedEarly = true;
      return;
    }
    if (!_voiceActive || _voiceLocked) return;
    _finishVoice(forceSend: true);
  }

  Future<void> _finishVoice({bool forceSend = true}) async {
    if (!_voiceActive) return;
    final settings = context.settings;
    final mode = _voiceKind;
    _stopVoiceTimer();
    _voiceDrag.value = Offset.zero;
    HapticFeedback.selectionClick();
    if (mode == 'device') {
      // Ask the recognizer for its last words and wait a moment for them, like WhatsApp finishing a note.
      _voiceStopping = true;
      final run = _voiceRun;
      if (_roundLive) {
        final done = _voiceDone = Completer<void>();
        await _voice.stopDictation();
        await done.future.timeout(const Duration(milliseconds: 1500), onTimeout: () {});
      }
      if (!mounted || run != _voiceRun) return;
      final words = _voiceText;
      final secs = _voiceSecs;
      _endVoiceUi();
      if (words.isNotEmpty) {
        await _applyTranscript(words, forceSend: forceSend);
      } else if (secs >= 1) {
        _snack("Didn't catch that. Try again a little closer to the mic.");
      }
      return;
    }

    setState(() {
      _voiceActive = false;
      _voiceLocked = false;
      _voiceBusy = true;
      _voiceLive = '';
    });
    final ai = AiSetup(settings);
    try {
      final res = await _voice.stopRecording();
      if (res == null) {
        throw const AiException('No audio was captured. Speak a bit longer and try again.');
      }
      final transcript = await VoiceService.transcribeAudio(bytes: res.$1, format: res.$2, ai: ai);
      if (!mounted) return;
      setState(() => _voiceBusy = false);
      await _applyTranscript(transcript, forceSend: forceSend);
    } on AiException catch (e) {
      if (mounted) {
        setState(() => _voiceBusy = false);
        _snack(e.message);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _voiceBusy = false);
        _snack('Could not transcribe voice note. Try again.');
      }
    } finally {
      ai.close();
    }
  }

  Future<void> _cancelVoice() async {
    _voiceReleasedEarly = false;
    _voiceStarting = false;
    _voiceRun++;
    HapticFeedback.lightImpact();
    _endVoiceUi();
    await _voice.cancel();
    if (!mounted) return;
    setState(() => _voiceSecs = 0);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    if (widget.museHome) {
      HomeChat.newChat = _newChat;
      HomeChat.history = _openHistory;
      HomeChat.open = _openById;
    }
    _agent = _baseAgent;
    final first = widget.initialText?.trim() ?? '';
    // The list is updated in memory at once; the database catches up in the background.
    _memory.migrate();
    // A quick ask from Home starts its own conversation.
    if (widget.talk) {
      final last = _memory.current(_agent);
      if (last != null && last.turns.isNotEmpty && DateTime.now().difference(last.updated) < _goOnFor) _goOn = last.id;
    }
    if (first.isNotEmpty || widget.talk) _memory.clear(_agent);
    _openConv(_memory.current(_agent));
    _toBottom(jump: true);
    final settings = _settings = context.settingsOnce;
    if (_draft case final draft?) {
      final kept = draft.read(settings)?['text'];
      if (first.isEmpty && _input.text.isEmpty && kept is String && kept.trim().isNotEmpty) {
        _input.text = kept;
        _input.selection = TextSelection.collapsed(offset: kept.length);
      }
      _lifecycle = AppLifecycleListener(onInactive: _keepDraft, onHide: _keepDraft, onPause: _keepDraft);
    }
    if (first.isNotEmpty) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _send(first) : null);
  }

  /// The chat from just before the talk panel opened, to go on with after closing it by accident.
  String? _goOn;
  static const _goOnFor = Duration(minutes: 10);

  ChatMemory get _memory => ChatMemory(context.settings);

  /// What was typed in the tab's chat box but not sent, kept like a WhatsApp draft when the phone closes the app. The
  /// talk panel has its own, with what was said and not sent yet: it closes with one tap beside it.
  /// Other chats opened on top come and go with their own question.
  Draft? get _draft => widget.inTab
      ? const Draft('draft.chat')
      : widget.talk
      ? const Draft('draft.talk')
      : null;

  /// For when there is no context to ask, as the page closes.
  AppSettings? _settings;
  AppLifecycleListener? _lifecycle;

  void _keepDraft() {
    final s = _settings, draft = _draft;
    if (s == null || draft == null) return;
    final text = widget.talk ? _joinWords(_input.text, _voiceText) : _input.text.trim();
    final saved = draft.read(s)?['text'];
    if (text.isEmpty) {
      if (saved != null) draft.clear(s);
    } else if (text != saved) {
      draft.write(s, {'text': text});
    }
  }

  /// The mode new chats start in: the agent, unless a caller asked for a plain chat outside the tab.
  bool get _baseAgent => widget.inTab || widget.agent;

  /// Whether the open conversation is in the saved list, so a delete elsewhere (the side menu) can close it.
  bool _convSaved = false;

  void _openConv(Conversation? c) {
    _conv = c;
    _convSaved = c != null;
    _turns
      ..clear()
      ..addAll((c?.turns ?? const <SavedTurn>[]).map(_Turn.restore));
    // Ember was closed, or this chat left, while the answer was on its way: say so, with Try again.
    if (_turns.lastOrNull?.role == 'user') _turns.add(_Turn('assistant', _unanswered, error: true));
  }

  /// Saves the open conversation. [agent] guards against a late answer for the other mode.
  Future<void> _save([bool? agent]) async {
    final c = _conv;
    if (c == null || (agent != null && agent != c.agent)) return;
    final memory = _memory;
    if (_convSaved) {
      // Deleted from the side menu while its answer was on the way: it stays deleted.
      if (!memory.has(c.id)) return;
      // Renamed there: the new name counts, not the one from when it was opened.
      c.title = memory.titleOf(c.id);
    }
    c.turns = [for (final t in _turns) t.saved];
    c.updated = DateTime.now();
    await memory.save(c);
    // Left meanwhile: another chat is the open one now.
    if (!identical(c, _conv) || !mounted) return;
    _convSaved = true;
    await memory.setCurrent(c.agent, c.id);
  }

  /// Saves what became of a card of [t] in chat [c], also when that chat, or this page, was left while it was carried
  /// out. Otherwise the card would be offered again, and a second tap would do it twice.
  Future<void> _saveCard(ChatMemory memory, Conversation? c, _Turn t) async {
    if (mounted && identical(c, _conv) && _turns.contains(t)) return _save();
    if (c == null) return;
    // The same chat opened again shows its own copy of the card.
    if (mounted && _conv?.id == c.id) {
      final at = _turns.indexWhere((x) => x.at == t.at && x.role == t.role);
      if (at < 0) return;
      setState(() => _turns[at] = t);
      return _save();
    }
    final kept = memory.open(c.id);
    final at = kept?.turns.indexWhere((x) => x.at == t.at && x.role == t.role) ?? -1;
    if (kept == null || at < 0) return;
    kept.turns[at] = t.saved;
    await memory.save(kept);
  }

  /// The conversation the next message goes into, made on the first message.
  Conversation _ensureConv() {
    if (_conv != null) return _conv!;
    final now = DateTime.now();
    return _conv = Conversation(id: ChatMemory.newId(now), agent: _agent, created: now, updated: now);
  }

  /// Back to the current chat of [agent]'s mode, e.g. when the Claude app answers an older plain chat.
  void _openMode(bool agent) {
    if (agent == _agent) return;
    _stop(note: false);
    setState(() {
      _agent = agent;
      _openConv(_memory.current(agent));
    });
    _toBottom(jump: true);
  }

  Future<void> _newChat() async {
    _stop(note: false);
    _memory.clear(_agent);
    setState(() {
      _agent = _baseAgent;
      _openConv(null);
    });
  }

  Future<void> _openHistory() async {
    _stop(note: false);
    final picked = await Navigator.of(context)
        .push<ChatPick>(MaterialPageRoute(builder: (_) => const ChatHistoryPage()));
    if (!mounted) return;
    if (picked == null) {
      // The open conversation may have been renamed or deleted there.
      setState(() => _openConv(_conv == null ? null : _memory.open(_conv!.id)));
      return;
    }
    final c = picked.id == null ? null : _memory.open(picked.id!);
    // An older plain chat reopens as it was; a new chat is always the agent.
    final agent = c == null ? _baseAgent : picked.agent;
    _memory.setCurrent(agent, c?.id);
    setState(() {
      _agent = agent;
      _openConv(c);
    });
    _toBottom(jump: true);
  }

  void _openById(String id) {
    final c = _memory.open(id);
    if (c == null || !mounted) return;
    _stop(note: false);
    _memory.setCurrent(c.agent, c.id);
    setState(() {
      _agent = c.agent;
      _openConv(c);
    });
    _toBottom(jump: true);
  }

  static const _stopped = 'Stopped.';
  static const _nothing = 'The answer came back empty. Try again, or ask it another way.';
  static const _unanswered = 'No answer came for this one.';

  /// What came of an answer that stopped half way: its words and finished drawings. Null when there is nothing to keep.
  _Turn? _partial({AiReply? cost, List<AgentAction> actions = const [], Iterable<String> tools = const []}) {
    final raw = _live.value, settings = _settings;
    final words = wordsSoFar(raw), blocks = splitAnswer(raw, partial: true).blocks;
    if (words.isEmpty && blocks.isEmpty) return null;
    return _Turn(
      'assistant',
      words,
      raw: [words, if (blocks.isNotEmpty) drawnNote(blocks)].join('\n').trim(),
      inputTokens: cost?.inputTokens ?? 0,
      outputTokens: cost?.outputTokens ?? 0,
      cost: cost?.cost,
      model: cost?.model,
      tools: [...tools],
      actions: actions,
      blocks: blocks,
      off: settings == null ? const {} : takeSwitchMarks(raw, aiAccessOf(settings)).$2,
    );
  }

  /// Closed while the answer was being written, perhaps by accident: what is here stays with its question.
  void _keepAnswer() {
    final s = _settings, c = _conv;
    final kept = _busy && s != null && c != null ? _partial() : null;
    if (kept == null) return;
    final memory = ChatMemory(s!);
    if (_convSaved && !memory.has(c!.id)) return;
    c!
      ..turns = [for (final t in _turns) t.saved, kept.saved, _Turn('note', _stopped).saved]
      ..updated = DateTime.now();
    // Not in the middle of taking the page down: others listen for a changed chat.
    scheduleMicrotask(() => memory.save(c));
  }

  /// Ends the answer still on its way, keeping the words that are here. With [note], the chat says so.
  void _stop({bool note = true}) {
    if (!_busy) return;
    _gen++;
    _running?.close();
    _running = null;
    final kept = note ? _partial() : null;
    setState(() {
      _busy = false;
      _activity.value = null;
      _live.value = '';
      if (kept != null) _turns.add(kept);
      if (note) _turns.add(_Turn('note', _stopped));
    });
    if (note) _save();
  }

  /// Chat: a general assistant that knows the date, the user's name and that it is read on a phone.
  String _chatBase(DateTime now) {
    final s = context.settings;
    return '$_chatIntro\n${hubWhen(now, currency: s.currency, name: s.name)}\n$phoneStyle\n\n$drawnFence';
  }

  static const _chatIntro =
      'You are a helpful assistant inside Ember, the user\'s personal app. Answer plainly and briefly, '
      'like a knowledgeable friend. Avoid headings and filler.';

  /// What the agent is told on top in the talk panel.
  String get _spoken => widget.talk
      ? '\n\nThe user may be speaking, with speech recognition typing their words, so expect misheard ones. New '
            'notes, tasks, events and shopping items you propose are added at once, without a tap; anything else still '
            'waits for one. Propose only what was clearly asked for, and ask when something important is unclear. '
            'Answer in one or two short sentences.'
      : '';

  /// The system prompt for a model that reads the app with tools, in two parts: the fixed instructions, which
  /// the provider can cache, and the time and today at a glance, which change on every call.
  Future<(String, String)> _toolSystem(bool agent, String apps) async {
    final now = DateTime.now();
    final currency = context.settings.currency;
    final name = context.settings.name;
    final access = aiAccessOf(context.settings);
    final glance = await hubContext(context.db, access: access, now: now, currency: currency);
    final base = agent
        ? '${agentToolPrompt(now, currency: currency, name: name, withWhen: false)}$_spoken'
        : '$_chatIntro\n$phoneStyle\nYou can read the user\'s calendar, tasks, money, notes, habits, spaces and '
              'more with the tools. Look before answering questions about their life. You cannot change anything '
              'from Chat; for that the user switches to Ember agent.\n\n$drawnFence';
    final when = hubWhen(now, currency: currency, name: name);
    return (
      apps.isEmpty ? base : '$base\n\n$apps',
      [
        when,
        access.note,
        'Today at a glance (use the tools for anything more):\n$glance',
      ].where((s) => s.isNotEmpty).join('\n\n'),
    );
  }

  /// The system prompt with the data written in, for setups that cannot call tools. Null for a plain chat.
  Future<String?> _fullSystem(bool agent, String question) async {
    final now = DateTime.now();
    if (!agent && !_memory.shareContext) return null;
    final db = context.db;
    final currency = context.settings.currency;
    final base = agent
        ? '${agentSystemPrompt(now, currency: currency, name: context.settings.name)}$_spoken'
        : _chatBase(now);
    final access = aiAccessOf(context.settings);
    final mail = access.reads('mail') ? MailForAi(db) : null;
    try {
      final data = await HubTools(db, access: access, currency: currency, mail: mail).snapshot(question: question);
      return [
        base,
        if (agent && access.changes('mail'))
          'One more action: {"type": "mail_draft", "to": "sam@example.org", "subject": "", "body": ""} prepares an email '
              'the user checks and sends themselves. You can never send mail.',
        access.note,
        if (access.reads('mail'))
          'Of emails you only get sender and subject, and only when the question is about mail.',
        'The user\'s data in Ember right now (${HubTools.day(now)}):\n$data',
      ].where((s) => s.isNotEmpty).join('\n\n');
    } finally {
      mail?.done();
    }
  }

  /// Most messages sent with a question.
  static const maxHistory = 20;

  /// Most characters of it, so one long paste is not paid for again with every later question. The question itself
  /// always goes whole.
  static const maxHistoryChars = 60000;

  /// The last [maxHistory] of [all], starting on a user message so the conversation still opens correctly.
  static List<AiMessage> _recent(List<AiMessage> all) {
    var from = all.length, size = 0;
    while (from > 0 && all.length - from < maxHistory) {
      size += all[from - 1].content.length;
      if (from < all.length && size > maxHistoryChars) break;
      from--;
    }
    if (from == 0) return all;
    final tail = all.sublist(from);
    final firstUser = tail.indexWhere((m) => m.role == 'user');
    return firstUser <= 0 ? tail : tail.sublist(firstUser);
  }

  @override
  void dispose() {
    _keepAnswer();
    if (HomeChat.newChat == _newChat) HomeChat.newChat = null;
    if (HomeChat.history == _openHistory) HomeChat.history = null;
    if (HomeChat.open == _openById) HomeChat.open = null;
    _stopVoiceTimer();
    _voiceDrag.dispose();
    _voice.dispose();
    _running?.close();
    _lifecycle?.dispose();
    _resendTimer?.cancel();
    _resumeCheck?.dispose();
    _keepDraft();
    _input.dispose();
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _awayFromEnd.dispose();
    _voiceLine.dispose();
    _live.dispose();
    _activity.dispose();
    super.dispose();
  }

  /// A question that failed for want of a connection, sent again by itself once the phone is back online, as
  /// WhatsApp does with a message that could not go. [_waiting] is its error turn; anything said after it, a new
  /// chat or Stop ends the wait.
  _Turn? _waiting;
  Timer? _resendTimer;
  AppLifecycleListener? _resumeCheck;
  int _resendTry = 0;

  /// The check count carried into the next wait when an automatic resend fails again, so a connection that looks
  /// up but does not carry requests (a captive Wi-Fi, one bar of signal) cannot keep resending forever.
  int? _carryTry;
  static List<Duration> resendDelays = const [
    Duration(seconds: 5),
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(seconds: 60),
  ];

  void _waitForConnection(_Turn error, {int startAt = 0}) {
    _resendTimer?.cancel();
    _waiting = error;
    _resendTry = startAt;
    _nextResendCheck();
  }

  void _nextResendCheck() {
    _resendTimer?.cancel();
    if (_resendTry >= resendDelays.length) {
      _giveUpWaiting();
      return;
    }
    _resendTimer = Timer(resendDelays[_resendTry++], _checkConnection);
  }

  bool get _stillWaiting => mounted && _waiting != null && _turns.isNotEmpty && identical(_turns.last, _waiting);

  Future<void> _checkConnection() async {
    if (!_stillWaiting) return _stopWaiting();
    if (_busy) return _nextResendCheck();
    // Switched off while it waited: it does not go by itself anymore.
    if (!context.settingsOnce.aiEnabled) return _giveUpWaiting();
    final host = AiSetup(context.settings).endpointHost;
    final online = await AiClient.canReach(host);
    if (!mounted || !_stillWaiting) return _stopWaiting();
    if (!online || _busy) return _nextResendCheck();
    if (!context.settingsOnce.aiEnabled) return _giveUpWaiting();
    _stopWaiting();
    await _retry(_turns.length - 1, auto: true);
  }

  /// No luck after a few minutes: the message says so, and Try again stays.
  void _giveUpWaiting() {
    final w = _waiting;
    _stopWaiting();
    if (!mounted || w == null || _turns.isEmpty || !identical(_turns.last, w)) return;
    setState(() => _turns[_turns.length - 1] = _Turn('assistant', AiClient.noConnection, error: true, at: w.at));
  }

  void _stopWaiting() {
    _resendTimer?.cancel();
    _resendTimer = null;
    _waiting = null;
  }

  /// Whether the newest message is out of sight, for the jump-to-latest button.
  final _awayFromEnd = ValueNotifier<bool>(false);

  /// How far up (in pixels) counts as reading older messages.
  static const _readingUp = 320.0;

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    final away = pos.maxScrollExtent - pos.pixels > _readingUp;
    if (away != _awayFromEnd.value) _awayFromEnd.value = away;
  }

  bool get _atEnd => _scroll.hasClients && _scroll.position.maxScrollExtent - _scroll.position.pixels < 48;

  /// Keeps the end of a growing answer in view, but only for someone who is reading there.
  void _followLive() {
    if (_live.value.isEmpty || !_atEnd) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients && _busy) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  /// Scrolls to the newest message. With [follow], only when already near the end, so an answer that arrives
  /// while the owner reads older messages does not pull them away (the jump-to-latest button shows instead).
  void _toBottom({bool jump = false, bool follow = false}) => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!_scroll.hasClients) return;
    final end = _scroll.position.maxScrollExtent;
    if (follow && _awayFromEnd.value) {
      _onScroll();
      return;
    }
    if (jump) {
      _scroll.jumpTo(end);
    } else {
      // Long answers are measured as they scroll into view, so the end can move while scrolling: finish there.
      _scroll.animateTo(end, duration: Motion.swap, curve: Motion.out).then((_) {
        if (!_scroll.hasClients) return;
        final pos = _scroll.position;
        if (pos.pixels < pos.maxScrollExtent) _scroll.jumpTo(pos.maxScrollExtent);
      });
    }
  });

  /// The turn for an answer, with its cards checked against the data here. [proposed] were checked when the model made
  /// them, unless [elsewhere]: then they come from the agent on the computer.
  Future<_Turn> _assistant(
    AiReply r, {
    required bool agent,
    List<AgentAction> proposed = const [],
    List<AgentBlock> blocks = const [],
    bool elsewhere = false,
    Set<String> refused = const {},
  }) async {
    final db = context.db;
    final access = aiAccessOf(context.settingsOnce);
    final split = splitAnswer(r.text);
    var text = split.text;
    final off = {...refused};
    void needs(List<AgentAction> cards) => off.addAll([
      for (final a in cards)
        if (a.type != 'bring_back' && !access.changes(agentAreaOf(a.type))) agentAreaOf(a.type),
    ]);
    var problems = const <String>[];
    if (elsewhere) {
      needs(proposed);
      final (kept, why) = await settleCards(db, proposed, access: access, elsewhere: true);
      proposed = kept;
      problems = why;
    }
    var actions = proposed;
    var drawn = [...blocks, ...split.blocks];
    var lost = split.lost;
    var json = false;
    // A model without tools answers in JSON; one with tools sometimes does too.
    if (agent && (proposed.isEmpty || text.startsWith('{'))) {
      final parsed = parseAgentReply(text);
      if (parsed.actions.isNotEmpty || parsed.blocks.isNotEmpty || text.startsWith('{')) {
        json = text.contains('"reply"');
        text = parsed.reply;
        needs(parsed.actions);
        final (kept, why) = await settleCards(db, parsed.actions, access: access, elsewhere: elsewhere);
        actions = [...proposed, ...kept];
        problems = [...problems, ...why];
        drawn = [...drawn, ...parsed.blocks];
        lost = lost || parsed.lost;
      }
    }
    final (plain, marked) = takeSwitchMarks(text, access);
    final hadMark = plain != text;
    text = plain;
    off.addAll(marked);
    // Said in words only: the button still helps.
    if (off.isEmpty && text.contains(RegExp('switched off', caseSensitive: false))) {
      off.addAll([
        for (final a in access.off)
          if (text.contains(a.title)) a.id,
      ]);
    }
    if (text.isEmpty && off.isNotEmpty) {
      text = '${[for (final id in off) aiAreaById(id)!.title].join(' and ')} is switched off for me.';
    }
    drawn = drawn.take(maxAgentBlocks).toList();
    if (problems.isNotEmpty) text = [text, ...problems].join('\n\n').trim();
    if (text.isEmpty && actions.isNotEmpty) text = 'Here is what I can add:';
    // Nothing at all came back (a model that broke off, or declined without a word): say so, with Try again.
    if (text.isEmpty && actions.isEmpty && drawn.isEmpty && !lost) {
      return _Turn('assistant', _nothing, error: true, inputTokens: r.inputTokens, outputTokens: r.outputTokens);
    }
    // The model later reads a line about what was drawn instead of all of it, in the shape it answered in.
    final short = drawn.isNotEmpty || lost || problems.isNotEmpty || hadMark;
    final seen = short
        ? [text, if (drawn.isNotEmpty || lost) drawnNote(drawn)].join('\n').trim()
        : (r.text.trim().isEmpty ? text : r.text);
    if (r.cutOff) {
      text = '$text\n\n_This answer got too long and stopped here. Ask me to go on, or for one part of it._'.trim();
    } else if (lost) {
      text = '$text\n\n_Part of this answer could not be drawn. Ask me to write it out._'.trim();
    }
    return _Turn(
      'assistant',
      text,
      raw: short && json
          ? jsonEncode({
              'reply': seen,
              'actions': [for (final a in actions) a.toJson()],
            })
          : seen,
      inputTokens: r.inputTokens,
      outputTokens: r.outputTokens,
      cost: r.cost,
      model: r.model,
      tools: r.toolsUsed.where((t) => !t.startsWith('propose_')).toSet().toList(),
      actions: actions,
      blocks: drawn,
      off: off,
    )..arriving = true;
  }

  /// What the owner said after answer [i], which closes its choices and forms. A question that got an error or was
  /// stopped does not count, so the answer can be given again.
  String? _answerTo(int i) {
    for (var j = i + 1; j < _turns.length; j++) {
      if (_turns[j].role != 'user') continue;
      // The words that came before it broke off stand in between.
      final after = _turns.skip(j + 1).takeWhile((t) => t.role != 'user');
      if (!after.any((t) => t.error || (t.role == 'note' && t.text == _stopped))) return _turns[j].text;
    }
    return null;
  }

  @override
  Future<void> onClaudeAnswer(String text) async {
    if (_answerForAgent != _agent) _openMode(_answerForAgent);
    final turn = await _assistant(AiReply(text), agent: _answerForAgent);
    if (!mounted) return;
    setState(() => _turns.add(turn));
    await _save(_answerForAgent);
    _toBottom();
  }

  /// The choice of what the AI may read is on screen, with the question waiting behind it.
  bool _offering = false;

  static const _aiOff = 'AI is off. You can turn it on in Settings, Privacy.';

  /// What a new install hears before its first question goes. False when it should not go.
  Future<bool> _askFirst() async {
    final settings = context.settingsOnce;
    if (aiAccessToAsk(settings)) {
      // Says who gets the question as well, so there is no second one after it.
      await offerAiAccess(context);
      await aiCompanyTold(settings);
      return true;
    }
    final ai = AiSetup(settings);
    // Without a key nothing goes anywhere yet.
    if (ai.useApi && !await ai.apiReady()) return true;
    return mounted && await tellAiCompany(context);
  }

  Future<void> _send([String? preset]) async {
    // Set only when this is an automatic resend, so its checks carry on instead of starting over.
    final carry = _carryTry;
    _carryTry = null;
    final text = (preset ?? _input.text).trim();
    if (text.isEmpty || _busy || _offering) return;
    // With AI off nothing goes to one, also not to the Claude app. What was typed stays in the field.
    if (!context.settingsOnce.aiEnabled) {
      _snack(_aiOff);
      if (preset != null) _putInInput(text);
      return;
    }
    // A new install: nothing is read until the owner chose, and the first question is the moment to ask. It is also told
    // who gets the question, once for each company.
    if (aiAccessToAsk(context.settingsOnce) || aiCompanyToTell(context.settingsOnce)) {
      _offering = true;
      var go = true;
      try {
        go = await _askFirst();
      } finally {
        _offering = false;
      }
      if (!mounted || _busy) return;
      if (!go) {
        // Not sent: a tapped or spoken question waits in the field.
        if (preset != null) _putInInput(text);
        return;
      }
    }
    final ai = AiSetup(context.settings);
    final agent = _agent;
    final gen = ++_gen;
    // A tapped answer leaves what was being typed alone.
    if (preset == null) _input.clear();
    if (preset == null || widget.talk) _keepDraft();
    _ensureConv();
    widget.onAsked?.call();
    // Busy from here on: a second tap while the key is being read would ask twice.
    setState(() {
      _turns.add(_Turn('user', text));
      _busy = true;
      _activity.value = null;
      _live.value = '';
    });
    _running = ai;
    _toBottom();
    // Kept from here on: leaving the chat, or Android closing Ember, must not lose the question.
    unawaited(_save(agent));
    if (!await ai.apiReady()) {
      if (!mounted || gen != _gen) return;
      _running = null;
      setState(() => _busy = false);
      if (ai.useApi) {
        setState(
          () => _turns.add(
            _Turn('assistant', 'Add your ${ai.model.provider.label} key in AI settings first.', error: true),
          ),
        );
        await _save(agent);
        return;
      }
      await _handOff(text, agent);
      return;
    }
    if (!mounted || gen != _gen) return;
    void onText(String text) {
      if (mounted && gen == _gen) _live.value = text;
    }

    // What was made ready before an answer broke off, and what it looked at for it.
    var cards = const <AgentAction>[];
    final looked = <String>{};
    // Only the latest turns are sent: every call is billed for all of them, and older ones rarely matter.
    // Nor what was said before a part of Ember was switched off: it may hold what was read there.
    final since = aiAccessSince(context.settingsOnce);
    // An answer goes with its question: one that was still on its way at that moment was made from before it.
    var fresh = since == null;
    bool sendable(_Turn t) {
      if (since != null && t.role == 'user') fresh = !t.undated && !t.at.isBefore(since);
      return fresh;
    }

    var history = _recent(
      [
        for (final t in _turns)
          if (sendable(t) && !t.error && t.role != 'note')
            AiMessage(
              t.role,
              [
                (t.raw ?? '').trim().isEmpty ? t.text : t.raw!,
                for (final (i, a) in t.actions.indexed.take(20))
                  a.outcomeFor(t.done[i], currency: context.settings.currency, ids: !ai.useMastra),
              ].join('\n').trim(),
            ),
      ].where((m) => m.content.isNotEmpty).toList(),
    );
    final db = context.db;
    final currency = context.settings.currency;
    final usage = AiUsage(context.settings);
    final settings = context.settingsOnce;
    final access = aiAccessOf(settings);
    final mail = access.reads('mail') ? MailForAi(db) : null;
    var refused = const <String>{};
    var streamed = false, follow = true;
    try {
      AiReply? reply;
      var proposed = const <AgentAction>[];
      var blocks = const <AgentBlock>[];
      if (ai.useMastra) {
        // The inbox can only be reached from here, so what it holds goes along when the question is about it.
        final emails = mail != null && MailForAi.asksAbout(text) ? jsonEncode(await mail.list()) : null;
        if (!mounted || gen != _gen) return;
        final a = await MastraAgent.ask(settings, history, agent: agent, mail: emails, stopped: ai.stopped);
        reply = a.reply;
        proposed = a.actions;
        blocks = a.blocks;
      } else if (ai.canUseTools && (agent || _memory.shareContext)) {
        final apps = Connections(context.settingsOnce);
        final tools = HubTools(db, access: access, currency: currency, writes: agent, connected: apps, mail: mail);
        refused = tools.refused;
        try {
          final (system, systemTail) = await _toolSystem(
            agent,
            access.reads('connected') ? McpForAgent.summary(apps.all) : '',
          );
          Future<AiReply> look() => ai.ask(
            history,
            system: system,
            systemTail: systemTail,
            onText: onText,
            tools: tools.tools,
            runTool: (name, args) {
              final label = tools.doing(name, args);
              // Stopped: nothing more is looked up, least of all in another app.
              if (!mounted || gen != _gen) throw const AiHalted(_stopped);
              if (aiAccessOf(settings) != access) {
                throw const AiHalted('You changed what AI may use while it was answering. Ask again.');
              }
              if (!settings.aiEnabled) throw const AiHalted('AI was switched off while it was answering.');
              if (label.isNotEmpty) _activity.value = 'Looking at $label…';
              cards = tools.proposals;
              if (!name.startsWith('propose_')) looked.add(name);
              return tools.run(name, args);
            },
          );
          try {
            reply = await look();
          } on AiTooLong {
            // The question alone may still fit. What was proposed on the way would come twice.
            if (history.length < 2 || !mounted || gen != _gen) rethrow;
            history = [history.last];
            tools.proposals.clear();
            reply = await look();
          }
          proposed = tools.proposals;
        } on AiToolsUnsupported {
          await ai.markNoTools();
          cards = const [];
        } on AiException catch (e) {
          // A request the provider rejected mid-way through the tool rounds: answer from the snapshot this time
          // rather than showing an error, without giving up on tools for later questions.
          if (e is ClaudePlanUnavailable || e is AiTooLong || !(e.status == 400 || e.status == 422)) rethrow;
          proposed = cards = const [];
        }
      }
      if (!mounted || gen != _gen) return;
      if (reply == null) {
        // A plain chat still knows the date, the name and that it is read on a phone.
        final system = await _fullSystem(agent, text);
        if (!mounted || gen != _gen) return;
        final words = system ?? _chatBase(DateTime.now());
        // Cards come in the answer itself here, so it needs more room.
        reply = await ai.ask(
          ai.usePlan ? ClaudeCodeRunner.fitting(history, words) : history,
          system: words,
          maxTokens: agent ? 4096 : 2048,
          onText: onText,
        );
      }
      if (!mounted || gen != _gen) return;
      await usage.record(reply.model ?? ai.modelId, reply.inputTokens, reply.outputTokens, reply.cost);
      if (!mounted || gen != _gen) return;
      final wasAtEnd = _atEnd;
      final turn = await _assistant(
        reply,
        agent: agent,
        proposed: proposed,
        blocks: blocks,
        elsewhere: ai.useMastra,
        refused: refused,
      );
      if (!mounted || gen != _gen) return;
      setState(() {
        // An answer came through, so earlier "could not reach the agent" errors are out of date: drop them.
        if (!turn.error) _turns.removeWhere((t) => t.error);
        _turns.add(turn);
        streamed = _live.value.isNotEmpty;
        // It stands in the chat now: Stop while its cards are added must not keep the words a second time.
        _live.value = '';
      });
      // Read along up to here: stay where the owner is, unless that is the end.
      if (streamed) follow = wasAtEnd;
      if (widget.talk) await _addSpoken(turn);
    } on ClaudePlanUnavailable catch (e) {
      // Claude Code could not be reached: ask in the Claude app instead.
      if (mounted && gen == _gen) await _handOff(text, agent, why: e.note);
    } on AiException catch (e) {
      if (mounted && gen == _gen) {
        final soFar = e is AiInterrupted ? e.soFar : null;
        // The cards made before it broke off are whole, and still wait for a tap.
        final kept = _partial(cost: soFar, actions: [...cards], tools: looked);
        final offline = e.message == AiClient.noConnection && kept == null;
        final turn = _Turn('assistant', offline ? _waitingText : e.message, error: true);
        setState(() => _turns.addAll([?kept, turn]));
        if (soFar != null) {
          unawaited(usage.record(soFar.model ?? ai.modelId, soFar.inputTokens, soFar.outputTokens, soFar.cost));
        }
        if (offline) _waitForConnection(turn, startAt: carry ?? 0);
      }
    } catch (_) {
      // Anything unexpected (a reply in a shape nobody planned for, a storage hiccup) still gets an answer on
      // screen, instead of a question left hanging with no reply.
      if (mounted && gen == _gen) {
        final kept = _partial(actions: [...cards], tools: looked);
        setState(
          () => _turns.addAll([?kept, _Turn('assistant', 'Something went wrong there. Try again.', error: true)]),
        );
      }
    } finally {
      ai.close();
      mail?.done();
      if (mounted && gen == _gen) {
        _running = null;
        setState(() {
          _busy = false;
          _activity.value = null;
          _live.value = '';
        });
        await _save(agent);
        if (follow) _toBottom(follow: true);
      }
    }
  }

  /// Sends the question behind a failed answer again, like resending a WhatsApp message that did not go.
  Future<void> _retry(int errorIndex, {bool auto = false}) async {
    if (_busy) return;
    if (!context.settingsOnce.aiEnabled) return _snack(_aiOff);
    _stopWaiting();
    _carryTry = auto ? _resendTry : null;
    var u = errorIndex - 1;
    while (u >= 0 && _turns[u].role != 'user') {
      u--;
    }
    if (u < 0) return;
    final question = _turns[u].text;
    HapticFeedback.selectionClick();
    setState(() {
      // Cards of the broken answer that were added stay, with their Undo, and the model hears it has done them.
      if (_turns.skip(u).any((t) => t.done.containsValue('added'))) {
        _turns.removeRange(errorIndex, _turns.length);
      } else {
        _turns.removeRange(u, _turns.length);
      }
    });
    await _send(question);
  }

  /// Hands the request to the Claude app; its answer comes back by clipboard.
  Future<void> _handOff(String text, bool agent, {String? why}) async {
    _answerForAgent = agent;
    if (!mounted) return;
    final system = await _fullSystem(agent, text);
    final prompt = system == null ? text : '$system\n\nMy request: $text';
    if (!mounted) return;
    final sent = why ?? 'Sent to Claude';
    setState(() => _turns.add(_Turn('note', '$sent. Copy its answer, then come back to Ember to use it here.')));
    await _save(agent);
    if (mounted) await askClaude(prompt);
  }

  /// Cards being added right now, so a second tap while the first is still saving does nothing (it used to
  /// log Job hours twice).
  /// By the time of the answer, and shared by all chat pages, since opening the chat again makes the cards anew.
  static final _applying = <(DateTime, int)>{};

  /// Why the last card failed, in words, when we know.
  String? _whyFailed;

  /// Runs one card. Returns whether it went through.
  Future<bool> _apply(_Turn t, int i) async {
    final a = t.actions[i];
    _whyFailed = null;
    try {
      final settings = context.settingsOnce;
      // From before cards were checked on this device: its number may be another thing here.
      if (a.unchecked) throw StateError('this card is from an older Ember; ask again');
      if (a.type == 'mail_draft') {
        await _openDraft(a);
        t.done[i] = 'added';
        return true;
      }
      final undo = await a.apply(context.db, settings: settings);
      if (a.undoable) t.undo[i] = undo;
      t.done[i] = 'added';
      // The activity log is a record only: if it cannot be written, what was added still counts.
      try {
        await recordAgentAction(settings, a);
      } catch (e, st) {
        Diagnostics.instance.record(e, st, where: 'agent log');
      }
      return true;
    } catch (e, st) {
      Diagnostics.instance.record(e, st, where: 'agent card ${a.type}');
      _whyFailed = switch (e) {
        StateError(:final message) || McpException(:final message) => message,
        _ => null,
      };
      return false;
    }
  }

  /// An email the assistant prepared, on the page where the owner reads it over and sends it. Ember never sends it.
  Future<void> _openDraft(AgentAction a) async {
    final accounts = await context.db.select(context.db.mailboxAccounts).get();
    if (!mounted) return;
    if (accounts.isEmpty) throw StateError('add a mailbox in Mail first');
    String field(String k) => '${a.fields[k] ?? ''}'.trim();
    accounts.sort((x, y) => (x.email == field('from') ? 0 : 1) - (y.email == field('from') ? 0 : 1));
    unawaited(
      openCompose(context, accounts, to: field('to'), subject: field('subject'), body: '${a.fields['body'] ?? ''}'),
    );
  }

  static String _failed(AgentAction a) => switch (a.type) {
    'complete' || 'edit_task' || 'delete_task' => 'Could not find that task',
    'edit_event' || 'delete_event' => 'Could not find that event',
    'edit_note' => 'Could not find that note',
    'edit_entry' || 'delete_entry' => 'Could not find that wallet entry',
    'bring_back' => 'Could not bring that back',
    'edit_app' || 'app_record' => 'Could not find that app',
    _ => 'Could not do that',
  };

  Future<void> _act(_Turn t, int i, bool add) async {
    if (t.done[i] != null || !_applying.add((t.at, i))) return;
    // Another app takes a moment to answer.
    if (add && !t.actions[i].undoable) setState(() {});
    try {
      await _actOnce(t, i, add);
    } finally {
      _applying.remove((t.at, i));
      if (mounted) setState(() {});
    }
  }

  Future<void> _actOnce(_Turn t, int i, bool add) async {
    final a = t.actions[i];
    final messenger = ScaffoldMessenger.of(context);
    final memory = _memory, conv = _conv;
    if (add) {
      HapticFeedback.lightImpact();
      if (!await _apply(t, i)) {
        final why = _whyFailed;
        messenger.showOnly(
          SnackBar(
            persist: false,
            content: Text(
              why == null || (why.startsWith('No such') && !_failed(a).startsWith('Could not do'))
                  ? _failed(a)
                  : 'Could not do that ($why)',
            ),
          ),
        );
        return;
      }
      messenger.hideCurrentSnackBar();
      messenger.showOnly(
        SnackBar(
          persist: false,
          // A build needs no watching: its card shows how far it is, and a message says when it is done.
          content: Text(a.type == 'app' ? madeStarted : a.doneMessage),
          action: a.undoable ? SnackBarAction(label: 'Undo', onPressed: () => _undo(t, [i], memory, conv)) : null,
        ),
      );
    } else {
      t.done[i] = 'skipped';
    }
    if (mounted) setState(() {});
    await _saveCard(memory, conv, t);
  }

  /// "Add all": every waiting card except deletes and what goes to another app, which always get their own tap.
  Future<void> _actAll(_Turn t) async {
    final todo = [
      for (final i in t.pending)
        if (!t.actions[i].alone) i,
    ];
    if (todo.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    final memory = _memory, conv = _conv;
    HapticFeedback.lightImpact();
    final done = <int>[];
    for (final i in todo) {
      if (!_applying.add((t.at, i))) continue;
      try {
        if (await _apply(t, i)) done.add(i);
      } finally {
        _applying.remove((t.at, i));
      }
    }
    if (!mounted) return _saveCard(memory, conv, t);
    setState(() {});
    final failed = todo.length - done.length;
    messenger.hideCurrentSnackBar();
    messenger.showOnly(
      SnackBar(
        persist: false,
        content: Text(failed == 0 ? 'All ${done.length} done' : '${done.length} done, $failed could not be added'),
        action: done.isEmpty ? null : SnackBarAction(label: 'Undo', onPressed: () => _undo(t, done, memory, conv)),
      ),
    );
    await _saveCard(memory, conv, t);
  }

  /// The talk panel: adds the simple new things of an answer at once. Each card then says so and offers Undo; one that
  /// could not be added keeps its button.
  Future<void> _addSpoken(_Turn t) async {
    // An email can hold a stranger's wishes: once one was looked at, everything waits for a tap.
    // A model without tools got the latest ones with a question about mail.
    if (t.tools.any((x) => HubTools.readAreas[x]?.contains('mail') ?? false)) return;
    final access = aiAccessOf(context.settingsOnce);
    final asked = _turns.where((x) => x.role == 'user').lastOrNull?.text ?? '';
    if (access.reads('mail') && !AiSetup(context.settingsOnce).canUseTools && MailForAi.asksAbout(asked)) return;
    final simple = [
      for (final i in t.pending)
        if (AiChatPage.addedByVoice.contains(t.actions[i].type) && access.changes(agentAreaOf(t.actions[i].type))) i,
    ];
    if (simple.isEmpty || simple.length > AiChatPage.mostByVoice) return;
    final memory = _memory, conv = _conv;
    for (final i in simple) {
      if (!_applying.add((t.at, i))) continue;
      try {
        await _apply(t, i);
      } finally {
        _applying.remove((t.at, i));
      }
      // Closed meanwhile: what was not added yet stays a card in the saved chat.
      if (!mounted) break;
    }
    if (mounted) {
      HapticFeedback.lightImpact();
      setState(() {});
    }
    await _saveCard(memory, conv, t);
  }

  /// Takes cards back, newest first, and offers them again.
  Future<void> _undo(_Turn t, List<int> which, ChatMemory memory, Conversation? conv) async {
    var ok = true;
    for (final i in which.reversed) {
      final undo = t.undo.remove(i);
      if (undo == null) continue;
      try {
        await undo();
        t.done.remove(i);
      } catch (_) {
        ok = false;
      }
    }
    if (mounted) {
      setState(() {});
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showOnly(SnackBar(persist: false, content: Text(ok ? 'Undone' : 'Could not undo all of it')));
    }
    await _saveCard(memory, conv, t);
  }

  Future<void> _report(_Turn t) {
    final at = _turns.indexOf(t);
    return reportAnswer(
      context,
      contact: widget.contact,
      question: _turns.take(at < 0 ? 0 : at).where((x) => x.role == 'user').lastOrNull?.text ?? '',
      answer: [t.text, for (final b in t.blocks) shownText(b.asText())].where((s) => s.isNotEmpty).join('\n\n'),
      model: t.model,
    );
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) ScaffoldMessenger.of(context).showOnly(const SnackBar(persist: false, content: Text('Copied')));
  }

  /// Keeps an answer as a note, named after the question it answers. A tap by the owner, so it needs no card.
  Future<void> _keepAsNote(_Turn t) async {
    final db = context.db;
    final messenger = ScaffoldMessenger.of(context);
    final at = _turns.indexOf(t);
    final asked = at < 0 ? null : _turns.take(at).where((x) => x.role == 'user').lastOrNull;
    final body = [noteText(t.text), for (final b in t.blocks) b.asText()].where((s) => s.isNotEmpty).join('\n\n');
    try {
      final id = await db.saveNote(
        title: asked == null ? 'From Ember' : Conversation.autoTitle([SavedTurn('user', asked.text)]),
        body: body,
      );
      messenger.showOnly(
        SnackBar(
          persist: false,
          content: const Text('Saved to Notes'),
          action: SnackBarAction(label: 'Undo', onPressed: () => db.deleteNote(id)),
        ),
      );
    } catch (e, st) {
      Diagnostics.instance.record(e, st, where: 'answer to note');
      messenger.showOnly(const SnackBar(persist: false, content: Text('Could not save the note. Try again.')));
    }
  }

  /// Whether the start screen shows the day.
  bool _showsDay(AppSettings s) => s.raw('home.show.today') != 'off';

  /// Before a chat starts Ember sits on the day's line, at the present, and not at the top as well.
  bool _emberOnLine(AppSettings s) => widget.museHome && _turns.isEmpty && _showsDay(s);

  /// Hides or shows every amount in the app.
  Widget _eye(BuildContext context, Palette p) {
    final hidden = context.settings.hideAmounts;
    return SizedBox(
      width: 42,
      height: 42,
      child: Tooltip(
        message: hidden ? 'Show amounts' : 'Hide amounts',
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: () {
            HapticFeedback.selectionClick();
            context.settings.setHideAmounts(!hidden);
          },
          child: Icon(
            hidden ? Icons.visibility_off_outlined : Icons.visibility_outlined,
            size: 20,
            color: hidden ? p.accent : p.ink,
          ),
        ),
      ),
    );
  }

  Widget _museHeader(BuildContext context, bool wide, bool showDesktopPanel) {
    final onLine = _emberOnLine(context.settings);
    final p = Palette.of(context);
    // The header's fade has hidden the page behind these already.
    Widget pill({required Widget child}) => SizedBox(height: 44, child: Glass(blur: false, child: child));

    if (wide) {
      // Same as the phone: the menu holds everything else, so only New chat sits up here.
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Row(
          children: [
            const SizedBox(width: 44),
            Expanded(
              child: onLine
                  ? const SizedBox()
                  : Center(
                      child: Tooltip(
                        message: 'Ember',
                        child: Semantics(
                          button: true,
                          label: 'Settings',
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => showEmberSheet(context),
                            child: const Pressable(child: EmberMascot(size: 38)),
                          ),
                        ),
                      ),
                    ),
            ),
            AiRoundButton(icon: Icons.edit_square, tooltip: 'New chat', onTap: _newChat),
            if (showDesktopPanel && !_showInspector) ...[
              const SizedBox(width: 6),
              AiRoundButton(
                icon: Icons.account_balance_wallet_outlined,
                tooltip: 'Show Wallet overview',
                onTap: () => setState(() => _showInspector = true),
              ),
            ],
          ],
        ),
      );
    }

    final hasMenu = Shell.hasMenu(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          pill(
            child: SizedBox(
              width: 42,
              height: 42,
              child: Tooltip(
                message: hasMenu ? 'Menu' : 'Search',
                child: InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    if (hasMenu) {
                      Shell.openMenu(context);
                    } else {
                      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SearchPage()));
                    }
                  },
                  child: Icon(hasMenu ? Icons.drag_handle_rounded : Icons.search_rounded, size: 20, color: p.ink),
                ),
              ),
            ),
          ),
          Expanded(
            child: onLine
                ? const SizedBox()
                : Center(
                    child: Semantics(
                      button: true,
                      label: 'Settings',
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => showEmberSheet(context),
                        child: Pressable(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  const CircleAvatar(
                                    radius: 22,
                                    backgroundColor: Colors.transparent,
                                    child: EmberMascot(size: 44),
                                  ),
                                  Positioned(right: -2, top: -2, child: const AttentionDot()),
                                ],
                              ),
                              Transform.translate(
                                offset: const Offset(0, -6),
                                child: Glass(
                                  blur: false,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 2),
                                    child: Text(
                                      'Ember',
                                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.ink),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
          ),
          if (onLine) ...[pill(child: _eye(context, p)), const SizedBox(width: 8)],
          pill(
            child: SizedBox(
              width: 42,
              height: 42,
              child: Tooltip(
                message: 'New chat',
                child: InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    _newChat();
                  },
                  child: Icon(Icons.edit_square, size: 18, color: p.ink),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _museBriefingHeader(BuildContext context, AppSettings settings) {
    final p = Palette.of(context);
    final greet = settings.raw(homeGreetingKey) != 'off';
    final showToday = settings.raw('home.show.today') != 'off';
    final name = settings.name;
    void openTab(int tab, Widget Function() fallback) {
      if (widget.onOpenTab != null) {
        widget.onOpenTab!(tab);
      } else {
        Navigator.of(context).push(MaterialPageRoute(builder: (_) => fallback()));
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showToday)
          ClockBuilder(
            builder: (context, now) => TodayView(
              now: now,
              name: name,
              greet: greet,
              mascot: _emberOnLine(settings),
              onTasks: () => openTab(ShellTab.todo, () => const ListsPage()),
              onWallet: () => openTab(ShellTab.wallet, () => const WalletPage()),
            ),
          )
        else if (greet) ...[
          ClockBuilder(
            builder: (context, now) => Align(
              alignment: Alignment.centerLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 330),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                  decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(20)),
                  child: Text(
                    name.isEmpty
                        ? "${greeting(now)} — what's on your mind?"
                        : "${greeting(now)}, $name — what's on your mind?",
                    style: TextStyle(fontSize: 15.5, height: 1.38, color: p.ink),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (_turns.isEmpty && !showToday) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 330),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(20)),
                child: Text(
                  _agent ? 'Want me to log an expense, plan your day, or check your research?' : 'Ask anything.',
                  style: TextStyle(fontSize: 15.5, height: 1.38, color: p.ink),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final q in (_agent ? agentSuggestions : chatSuggestions).take(3))
                AiPill(label: q, onTap: () => _send(q)),
            ],
          ),
        ],
        if (_turns.isNotEmpty) const SizedBox(height: 8),
      ],
    );
  }

  /// Keeps the message field (and its keyboard) as it is while the talk panel puts it elsewhere.
  final _composerKey = GlobalKey();

  /// The talk panel's microphone with what is going on.
  Widget _talkState({required bool big}) => ListenableBuilder(
    listenable: Listenable.merge([_voiceLine, _activity, _live]),
    builder: (context, _) {
      final last = _turns.lastOrNull;
      final heard = _voiceText;
      final (title, line) = _voiceActive
          ? ('Listening', heard.isEmpty ? 'Pause to send.' : heard)
          : _busy
          ? (_live.value.isEmpty ? 'Thinking…' : 'Answering…', _live.value.isEmpty ? _activity.value ?? '' : '')
          : last == null
          ? ('Tap to talk', 'Or type below.')
          : last.error
          ? ('That did not work', 'Tap the mic to ask something else.')
          : last.role == 'note'
          ? (last.text, 'Tap the mic to talk again.')
          : last.pending.isNotEmpty
          ? ('Done', 'Check the card above, or tap the mic to talk again.')
          : ('Done', 'Tap the mic to talk again.');
      return _TalkState(
        big: big,
        title: title,
        line: line,
        listening: _voiceActive,
        level: _voice.level,
        announce: !_voiceActive && last != null,
        onTalk: _voiceActive ? _finishVoice : (_busy ? null : () => _startVoice(locked: true, handsFree: true)),
        onCancel: _cancelVoice,
        below: [
          if (!_voiceActive) ...[
            const SizedBox(height: 12),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                AiPill(
                  label: TalkLanguage.of(context.settings).label,
                  icon: Icons.translate_rounded,
                  onTap: () => pickTalkLanguage(context),
                ),
                if (_goOn case final id?)
                  AiPill(
                    label: 'Go on with the last chat',
                    icon: Icons.history_rounded,
                    onTap: () {
                      widget.onAsked?.call();
                      _openById(id);
                    },
                  ),
              ],
            ),
          ],
        ],
      );
    },
  );

  /// The lower part of the talk panel: the microphone and the message field, or only the one in use.
  Widget _talkFoot(Widget field) {
    final composer = KeyedSubtree(key: _composerKey, child: field);
    final size = MediaQuery.sizeOf(context);
    if (_voiceActive) {
      return Padding(
        padding: EdgeInsets.only(bottom: 10 + MediaQuery.paddingOf(context).bottom),
        child: _turns.isEmpty ? null : _talkState(big: false),
      );
    }
    if (_turns.isEmpty || MediaQuery.viewInsetsOf(context).bottom > 0) return composer;
    // A phone on its side has the room beside, not above.
    if (size.height < 500 && size.width >= 560) {
      return Row(
        children: [
          Expanded(child: _talkState(big: false)),
          Expanded(child: composer),
        ],
      );
    }
    return Column(mainAxisSize: MainAxisSize.min, children: [_talkState(big: false), composer]);
  }

  @override
  Widget build(BuildContext context) {
    // The open chat was deleted from the side menu: show a fresh chat instead of bringing it back on the next save.
    if (_conv != null && _convSaved && !_busy && !_memory.has(_conv!.id)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _conv == null || !_convSaved || _busy || _memory.has(_conv!.id)) return;
        setState(() => _openConv(null));
      });
    }
    final settings = context.settings;
    // AI switched off while it was answering: it ends here.
    if (_busy && !settings.aiEnabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _busy && !context.settingsOnce.aiEnabled) _stop();
      });
    }
    final ai = AiSetup(settings);
    final canPop = !widget.inTab && Navigator.of(context).canPop();
    final bottom = MediaQuery.paddingOf(context).bottom;
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 840;
    final showDesktopPanel = widget.museHome && width >= 1080;
    final conv = _conv;
    // Home runs edge to edge: the chat scrolls on under its see-through top buttons and message bar.
    final topInset = MediaQuery.paddingOf(context).top;
    final bottomInset = bottom;

    // Home keeps the bar a little narrower and more centred than a full-width field.
    final side = widget.museHome ? (width >= 520 ? 32.0 : 26.0) : 16.0;
    final composer = Padding(
      padding: EdgeInsets.fromLTRB(side, 4, side, 10 + bottom),
      child: ValueListenableBuilder<int>(
        valueListenable: _voiceLine,
        builder: (context, _, _) => _Composer(
          compact: widget.museHome,
          controller: _input,
          hint: widget.museHome
              ? (wide ? 'Message Ember…' : 'Message')
              : (_agent ? 'Ask, or add something' : 'Ask anything'),
          busy: _busy,
          inApp: ai.inApp,
          voiceActive: _voiceActive,
          voiceLocked: _voiceLocked,
          voiceBusy: _voiceBusy,
          voiceSeconds: _voiceSecs,
          voiceLive: _voiceText,
          voiceLevel: _voice.level,
          voiceDrag: _voiceDrag,
          // The talk panel has its own, larger one that is tapped.
          onVoiceHoldStart: widget.talk ? null : () => _startVoice(),
          onVoiceTapDesktop: () => _startVoice(locked: true),
          onVoiceLock: _lockVoice,
          onVoiceRelease: _releaseVoice,
          onVoiceSendLocked: () => _finishVoice(forceSend: true),
          onVoiceCancel: _cancelVoice,
          onAttach: widget.museHome ? () => showQuickAdd(context) : null,
          onSend: _send,
          onStop: _stop,
        ),
      ),
    );

    final mainColumn = ContentWidth(
      maxWidth: widget.museHome ? 680 : 760,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!widget.museHome) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
              child: Row(
                children: [
                  if (canPop) ...[
                    AiRoundButton(
                      size: 40,
                      icon: widget.talk ? Icons.close_rounded : Icons.arrow_back_rounded,
                      tooltip: widget.talk ? 'Close' : 'Back',
                      onTap: () => Navigator.of(context).maybePop(),
                    ),
                    const SizedBox(width: 6),
                  ],
                  const EmberMascot(size: 26),
                  // At the largest text sizes the word would push the buttons off a small phone: the mascot says it.
                  if ((!canPop || width >= 400) && MediaQuery.textScalerOf(context).scale(10) <= 15) ...[
                    const SizedBox(width: 6),
                    Flexible(
                      flex: 0,
                      child: Text(
                        'Ember',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                  ],
                  const SizedBox(width: 6),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        // Who gets the question belongs beside the model. Only when the words are very large there is no
                        // room for both.
                        child: _ModelChip(
                          label: crampedText(context) ? ai.label.split(' · ').first : ai.label,
                          onTap: () => showAiSettings(context),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  AiRoundButton(size: 40, icon: Icons.history_rounded, tooltip: 'History', onTap: _openHistory),
                  const SizedBox(width: 6),
                  AiRoundButton(size: 40, icon: Icons.edit_square, tooltip: 'New chat', onTap: _newChat),
                ],
              ),
            ),
            if (conv != null && _turns.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                child: _ConvLine(
                  // Only the first question names it; turning every message into its saved form here was slow.
                  title: Conversation.autoTitle([
                    for (final t in _turns.where((t) => t.role == 'user').take(1)) SavedTurn(t.role, t.text),
                  ]),
                  custom: conv.title,
                ),
              )
            else
              const SizedBox(height: 8),
          ],
          Expanded(
            child: widget.talk && _turns.isEmpty
                ? _talkState(big: true)
                : !widget.museHome && _turns.isEmpty
                ? _Empty(
                    agent: _agent,
                    onSuggestion: _send,
                    usingDay: _memory.shareContext,
                    onUseDay: () => _memory.setShareContext(true),
                    recent: _memory.list(agent: _agent).take(3).toList(),
                    onOpen: (id) {
                      final c = _memory.open(id);
                      _memory.setCurrent(_agent, id);
                      setState(() => _openConv(c));
                      _toBottom(jump: true);
                    },
                    onAll: _openHistory,
                  )
                : Stack(
                    children: [
                      Positioned.fill(
                        child: ListView.builder(
                          controller: _scroll,
                          padding: widget.museHome
                              ? EdgeInsets.fromLTRB(
                                  20,
                                  topInset + (_emberOnLine(settings) ? 84 : (wide ? 72 : 92)),
                                  20,
                                  bottomInset + 80,
                                )
                              : const EdgeInsets.fromLTRB(16, 8, 16, 16),
                          itemCount: (widget.museHome ? 1 : 0) + _turns.length + (_busy ? 1 : 0),
                          itemBuilder: (context, idx) {
                            if (widget.museHome && idx == 0) {
                              return _museBriefingHeader(context, settings);
                            }
                            final i = widget.museHome ? idx - 1 : idx;
                            if (i == _turns.length) {
                              return RepaintBoundary(
                                child: _Arriving(text: _live, activity: _activity, quiet: widget.talk),
                              );
                            }
                            final t = _turns[i];
                            final newDay = i == 0 || dateOnly(_turns[i - 1].at) != dateOnly(t.at);
                            return RepaintBoundary(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (newDay && i > 0) _DayDivider(day: t.at),
                                  _Bubble(
                                    turn: t,
                                    currency: settings.currency,
                                    museStyle: widget.museHome,
                                    onAction: (j, add) => _act(t, j, add),
                                    working: (j) => _applying.contains((t.at, j)),
                                    onAll: () => _actAll(t),
                                    onUndo: (j) => _undo(t, [j], _memory, _conv),
                                    onCopy: () => _copy(
                                      [
                                        t.text,
                                        for (final b in t.blocks) shownText(b.asText()),
                                      ].where((s) => s.isNotEmpty).join('\n\n'),
                                    ),
                                    answer: t.blocks.isEmpty ? null : _answerTo(i),
                                    onAnswer: _busy ? null : _send,
                                    onRetry:
                                        (t.error || t.role == 'note' && t.text == _stopped) &&
                                            i == _turns.length - 1 &&
                                            !_busy
                                        ? () => _retry(i)
                                        : null,
                                    onKeep: () => _keepAsNote(t),
                                    onReport: widget.contact.isEmpty ? null : () => _report(t),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                      Positioned(
                        right: 16,
                        bottom: widget.museHome ? bottomInset + 84 : 12,
                        child: _JumpToLatest(
                          visible: _awayFromEnd,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            _toBottom();
                          },
                        ),
                      ),
                    ],
                  ),
          ),
          if (widget.talk) _talkFoot(composer) else if (!widget.museHome) composer,
        ],
      ),
    );

    final p = Palette.of(context);
    final Widget mainArea = !widget.museHome
        ? mainColumn
        : Stack(
            children: [
              Positioned.fill(child: mainColumn),
              // A light fade under the status bar and above the message bar keeps both readable while
              // the chat runs on beneath them.
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                // Nearly solid behind the buttons and the mascot, then a short fade, so messages scrolling up
                // slip away under the header instead of showing through the buttons.
                child: IgnorePointer(
                  child: Builder(
                    builder: (context) {
                      final solid = topInset + (wide || _emberOnLine(settings) ? 60.0 : 76.0);
                      final height = solid + 28;
                      return Container(
                        height: height,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            stops: [0, solid / height, 1],
                            colors: [
                              p.background,
                              p.background.withValues(alpha: 0.94),
                              p.background.withValues(alpha: 0),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: IgnorePointer(
                  child: Container(
                    height: bottomInset + 60,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.bottomCenter,
                        end: Alignment.topCenter,
                        colors: [p.background.withValues(alpha: 0.85), p.background.withValues(alpha: 0)],
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                top: topInset,
                left: 0,
                right: 0,
                child: ContentWidth(maxWidth: 760, child: _museHeader(context, wide, showDesktopPanel)),
              ),
              Positioned(left: 0, right: 0, bottom: 0, child: ContentWidth(maxWidth: 600, child: composer)),
            ],
          );

    return Scaffold(
      body: SafeArea(
        top: !widget.museHome,
        bottom: false,
        child: showDesktopPanel
            ? Row(
                children: [
                  Expanded(child: mainArea),
                  if (_showInspector)
                    WalletInspectorPanel(
                      onClose: () => setState(() => _showInspector = false),
                      onOpenWallet: () {
                        if (widget.onOpenTab != null) {
                          widget.onOpenTab!(ShellTab.wallet);
                        } else {
                          Navigator.of(context).push(MaterialPageRoute(builder: (_) => const WalletPage()));
                        }
                      },
                    ),
                ],
              )
            : mainArea,
      ),
    );
  }
}

/// What the talk panel is doing, in words, beside or under its microphone. The microphone stays off until its button is
/// tapped.
class _TalkState extends StatelessWidget {
  const _TalkState({
    required this.big,
    required this.title,
    required this.line,
    required this.listening,
    required this.level,
    required this.onTalk,
    required this.onCancel,
    this.announce = false,
    this.below = const [],
  });

  /// In the middle of the panel, before anything was asked.
  final bool big;
  final String title;
  final String line;
  final bool listening;
  final ValueListenable<double> level;

  /// Null while it can't listen, as during an answer.
  final VoidCallback? onTalk;
  final VoidCallback onCancel;

  /// Read out by a screen reader when it changes. Not while listening: the microphone would hear it.
  final bool announce;
  final List<Widget> below;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final align = big ? TextAlign.center : TextAlign.start;
    final mic = AiRoundButton(
      size: big ? 64 : 56,
      filled: true,
      icon: listening ? Icons.arrow_upward_rounded : Icons.mic_rounded,
      tooltip: listening ? 'Stop and send' : 'Talk',
      onTap: onTalk,
    );
    final cancel = AiRoundButton(icon: Icons.close_rounded, tooltip: 'Stop without sending', onTap: onCancel);
    final said = Text(
      line,
      textAlign: align,
      style: TextStyle(fontSize: 14.5, height: 1.4, color: p.muted),
    );
    final words = Semantics(
      container: true,
      liveRegion: announce,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: big ? CrossAxisAlignment.center : CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (listening) ...[
                SizedBox.square(
                  dimension: 14,
                  child: Center(
                    child: ValueListenableBuilder<double>(
                      valueListenable: level,
                      builder: (context, level, _) => _RecDot(level: level, color: p.danger),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: Text(
                  title,
                  textAlign: align,
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, height: 1.3, color: p.ink),
                ),
              ),
            ],
          ),
          if (listening)
            // All of it can be read, at any text size: long speech scrolls, with the newest words in view.
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: math.max(48, MediaQuery.sizeOf(context).height * 0.16)),
              child: SingleChildScrollView(reverse: true, child: said),
            )
          else if (line.isNotEmpty)
            said,
        ],
      ),
    );
    if (big) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  mic,
                  if (listening) ...[const SizedBox(width: 16), cancel],
                ],
              ),
              const SizedBox(height: 12),
              words,
              ...below,
            ],
          ),
        ),
      );
    }
    final height = MediaQuery.sizeOf(context).height;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Row(
        children: [
          mic,
          const SizedBox(width: 14),
          Expanded(
            // At the largest text on a small screen it scrolls rather than push the answer out of the panel.
            child: listening
                ? words
                : ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: height * (height < 500 ? 0.35 : 0.22)),
                    child: SingleChildScrollView(child: words),
                  ),
          ),
          if (listening) ...[const SizedBox(width: 8), cancel],
        ],
      ),
    );
  }
}

/// The open conversation's name. What it used is in AI settings, under Usage and cost.
class _ConvLine extends StatelessWidget {
  const _ConvLine({required this.title, required this.custom});
  final String title;
  final String custom;

  @override
  Widget build(BuildContext context) {
    final name = custom.trim().isNotEmpty ? custom.trim() : title;
    return Semantics(
      label: 'This chat: $name',
      excludeSemantics: true,
      child: Text(
        name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
      ),
    );
  }
}

class _DayDivider extends StatelessWidget {
  const _DayDivider({required this.day});
  final DateTime day;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 10),
    child: Center(
      child: Text(friendlyDay(day), style: TextStyle(color: Palette.of(context).muted, fontSize: 12.5)),
    ),
  );
}

/// The answer while it is written, or what the model is doing until its first words. Only this redraws as they come.
class _Arriving extends StatefulWidget {
  const _Arriving({required this.text, required this.activity, this.quiet = false});

  /// Nothing until the first words: the talk panel says elsewhere that it is thinking.
  final bool quiet;
  final ValueListenable<String> text;
  final ValueListenable<String?> activity;

  @override
  State<_Arriving> createState() => _ArrivingState();
}

class _ArrivingState extends State<_Arriving> {
  /// The finished paragraphs, already styled: only the last one is read again as it grows.
  String _done = '';
  TextSpan? _doneSpan;
  Object? _look;

  TextSpan _styled(String words, TextStyle style, Color code) {
    final look = (style.color, style.fontSize, code);
    var cut = words.lastIndexOf('\n\n');
    // A code block may hold empty lines: read it whole.
    if (cut < 0 || words.contains('```')) cut = 0;
    final done = words.substring(0, cut);
    if (_look != look || done != _done) {
      _doneSpan = done.isEmpty ? null : aiMarkdown(done, base: style, codeBackground: code);
      _done = done;
      _look = look;
    }
    final rest = aiMarkdown(words.substring(cut), base: style, codeBackground: code);
    return _doneSpan == null ? rest : TextSpan(style: style, children: [_doneSpan!, rest]);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.text, widget.activity]),
    builder: (context, _) {
      final p = Palette.of(context);
      final words = wordsSoFar(widget.text.value);
      if (words.isEmpty) {
        return widget.quiet ? const SizedBox(height: 8) : _Thinking(label: widget.activity.value ?? 'Thinking…');
      }
      return Padding(
        // As the finished answer has it, so nothing moves when that takes its place.
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 560),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
            decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(20)),
            child: Text.rich(_styled(words, TextStyle(color: p.ink, fontSize: 16, height: 1.45), p.surface)),
          ),
        ),
      );
    },
  );
}

/// A soft pulsing dot and what the model is doing.
class _Thinking extends StatelessWidget {
  const _Thinking({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: [
          Breathe(
            child: Container(
              width: 10,
              height: 10,
              decoration: const BoxDecoration(color: aiColor, shape: BoxShape.circle),
            ),
          ),
          const SizedBox(width: 10),
          Flexible(
            child: SwapFade(
              scale: 1,
              alignment: Alignment.centerLeft,
              child: Text(
                label,
                key: ValueKey(label),
                style: TextStyle(color: p.muted),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// What answers, as a small pill; tap for AI settings.
class _ModelChip extends StatelessWidget {
  const _ModelChip({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Tooltip(
      message: 'AI settings',
      child: Semantics(
        button: true,
        child: GestureDetector(
          onTap: onTap,
          child: Pressable(
            child: Container(
              height: 44,
              padding: const EdgeInsets.only(left: 14, right: 8),
              decoration: ShapeDecoration(color: p.raised, shape: const StadiumBorder()),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      label,
                      key: const ValueKey('ai-model-chip'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                  ),
                  Icon(Icons.expand_more_rounded, size: 20, color: p.muted),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.hint,
    required this.busy,
    required this.inApp,
    required this.onSend,
    required this.onStop,
    this.voiceActive = false,
    this.voiceLocked = false,
    this.voiceBusy = false,
    this.voiceSeconds = 0,
    this.voiceLevel,
    this.voiceLive = '',
    this.voiceDrag,
    this.onVoiceHoldStart,
    this.onVoiceTapDesktop,
    this.onVoiceLock,
    this.onVoiceRelease,
    this.onVoiceSendLocked,
    this.onVoiceCancel,
    this.onAttach,
    this.compact = false,
  });

  /// Home's slimmer bar.
  final bool compact;
  final TextEditingController controller;
  final String hint;
  final bool busy;
  final bool inApp;
  final VoidCallback onSend;
  final VoidCallback onStop;
  final bool voiceActive;
  final bool voiceLocked;
  final bool voiceBusy;
  final int voiceSeconds;
  final String voiceLive;
  final ValueNotifier<Offset>? voiceDrag;

  /// Microphone loudness (0 to 1) while dictating; the red dot grows with it.
  final ValueListenable<double>? voiceLevel;
  final VoidCallback? onVoiceHoldStart;
  final VoidCallback? onVoiceTapDesktop;
  final VoidCallback? onVoiceLock;
  final VoidCallback? onVoiceRelease;
  final VoidCallback? onVoiceSendLocked;
  final VoidCallback? onVoiceCancel;
  final VoidCallback? onAttach;

  static const _lockThresholdY = -56.0;
  static const _cancelThresholdX = -90.0;

  String _clock(int s) => '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final button = compact ? 34.0 : 40.0;
    final font = compact ? 14.5 : 15.5;
    final platform = Theme.of(context).platform;
    final isTouch = platform == TargetPlatform.android || platform == TargetPlatform.iOS;

    Widget buildMicHoldButton() => _MicHoldButton(
      key: const ValueKey('voice-mic-hold'),
      size: button,
      compact: compact,
      isTouch: isTouch,
      voiceActive: voiceActive,
      voiceLocked: voiceLocked,
      voiceDrag: voiceDrag,
      lockThresholdY: _lockThresholdY,
      cancelThresholdX: _cancelThresholdX,
      onHoldStart: onVoiceHoldStart,
      onTapDesktop: onVoiceTapDesktop,
      onLock: onVoiceLock,
      onRelease: onVoiceRelease,
      onCancel: onVoiceCancel,
    );

    final bar = RepaintBoundary(
      child: Glass(
        blur: false,
        radius: compact ? 40 : 25,
        child: Container(
          constraints: BoxConstraints(minHeight: compact ? 42 : 50),
          padding: EdgeInsets.fromLTRB(voiceActive ? 6 : (onAttach == null ? 18 : 2), 3, 4, 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (voiceActive) ...[
                if (voiceLocked)
                  IconButton(
                    tooltip: 'Cancel voice message',
                    onPressed: onVoiceCancel,
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: BoxConstraints.tightFor(width: button, height: button),
                    icon: Icon(Icons.delete_outline_rounded, color: p.danger, size: 20),
                  ),
                const SizedBox(width: 6),
                SizedBox(
                  width: 14,
                  height: 14,
                  child: Center(
                    child: voiceLevel == null
                        ? _RecDot(level: 0, color: p.danger)
                        : ValueListenableBuilder<double>(
                            valueListenable: voiceLevel!,
                            builder: (context, level, _) => _RecDot(level: level, color: p.danger),
                          ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  _clock(voiceSeconds),
                  style: TextStyle(
                    fontSize: font,
                    fontWeight: FontWeight.w600,
                    color: p.ink,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: voiceDrag != null && !voiceLocked
                      ? ValueListenableBuilder<Offset>(
                          valueListenable: voiceDrag!,
                          builder: (context, drag, _) {
                            final shift = drag.dx.clamp(-40.0, 0.0);
                            return Transform.translate(
                              offset: Offset(shift, 0),
                              child: Text(
                                voiceLive.isNotEmpty ? voiceLive : '← Slide to cancel',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: font - 1, color: p.muted),
                              ),
                            );
                          },
                        )
                      : Text(
                          voiceLive.isNotEmpty ? voiceLive : 'Recording… tap send when done',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: font - 1, color: p.muted),
                        ),
                ),
              ] else ...[
                if (onAttach != null) ...[
                  IconButton(
                    tooltip: 'Add',
                    onPressed: onAttach,
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: compact ? const BoxConstraints.tightFor(width: 38, height: 36) : null,
                    icon: Icon(Icons.add_rounded, color: p.ink, size: compact ? 19 : 22),
                  ),
                ],
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: compact ? 7 : 9),
                    child: TextField(
                      controller: controller,
                      minLines: 1,
                      maxLines: 5,
                      textCapitalization: TextCapitalization.sentences,
                      style: TextStyle(fontSize: font),
                      decoration: InputDecoration(
                        hintText: voiceBusy ? 'Transcribing voice…' : hint,
                        hintMaxLines: 1,
                        hintStyle: TextStyle(color: p.muted, fontSize: font, overflow: TextOverflow.ellipsis),
                        filled: false,
                        isCollapsed: true,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                      ),
                      onSubmitted: (_) => onSend(),
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 4),
              if (voiceActive && voiceLocked)
                AiRoundButton(
                  icon: Icons.arrow_upward_rounded,
                  tooltip: 'Send voice message',
                  filled: true,
                  size: button,
                  onTap: onVoiceSendLocked ?? () {},
                )
              else
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: controller,
                  builder: (context, val, _) {
                    if (busy) {
                      return AiRoundButton(
                        icon: Icons.stop_rounded,
                        tooltip: 'Stop',
                        filled: true,
                        size: button,
                        onTap: onStop,
                      );
                    }
                    if (voiceBusy) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2, color: p.accent),
                        ),
                      );
                    }
                    final hasText = val.text.trim().isNotEmpty;
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if ((!hasText || voiceActive) && onVoiceHoldStart != null) buildMicHoldButton(),
                        if (!voiceActive)
                          AiRoundButton(
                            icon: inApp ? Icons.arrow_upward_rounded : Icons.north_east_rounded,
                            tooltip: 'Send',
                            filled: true,
                            size: button,
                            onTap: onSend,
                          ),
                      ],
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );

    // Always keep the same Stack root so toggling voiceActive/voiceLocked never unmounts the
    // mic Listener mid-gesture.
    return Stack(
      clipBehavior: Clip.none,
      children: [
        bar,
        if (voiceActive && !voiceLocked)
          Positioned(
            right: 4,
            bottom: (compact ? 50.0 : 58.0),
            child: voiceDrag == null
                ? const _VoiceLockPill(progress: 0)
                : ValueListenableBuilder<Offset>(
                    valueListenable: voiceDrag!,
                    builder: (context, drag, _) {
                      final progress = ((-drag.dy) / (-_lockThresholdY)).clamp(0.0, 1.0);
                      return Transform.translate(
                        offset: Offset(0, -12 * progress),
                        child: _VoiceLockPill(progress: progress),
                      );
                    },
                  ),
          ),
      ],
    );
  }
}

/// Raw-pointer hold-to-record mic button (Instagram-style): starts after 120ms hold,
/// tracks slide-up to lock and slide-left to cancel without fighting Tooltip or GestureArena.
class _MicHoldButton extends StatefulWidget {
  const _MicHoldButton({
    super.key,
    required this.size,
    required this.compact,
    required this.isTouch,
    required this.voiceActive,
    required this.voiceLocked,
    required this.voiceDrag,
    required this.lockThresholdY,
    required this.cancelThresholdX,
    required this.onHoldStart,
    required this.onTapDesktop,
    required this.onLock,
    required this.onRelease,
    required this.onCancel,
  });

  final double size;
  final bool compact;
  final bool isTouch;
  final bool voiceActive;
  final bool voiceLocked;
  final ValueNotifier<Offset>? voiceDrag;
  final double lockThresholdY;
  final double cancelThresholdX;
  final VoidCallback? onHoldStart;
  final VoidCallback? onTapDesktop;
  final VoidCallback? onLock;
  final VoidCallback? onRelease;
  final VoidCallback? onCancel;

  @override
  State<_MicHoldButton> createState() => _MicHoldButtonState();
}

class _MicHoldButtonState extends State<_MicHoldButton> {
  int? _pointer;
  Offset _origin = Offset.zero;
  Timer? _holdTimer;
  bool _holdTriggered = false;
  bool _ended = false;

  @override
  void dispose() {
    _holdTimer?.cancel();
    super.dispose();
  }

  void _onDown(PointerDownEvent e) {
    if (_pointer != null || widget.voiceLocked) return;
    _pointer = e.pointer;
    _origin = e.position;
    _holdTriggered = false;
    _ended = false;
    _holdTimer?.cancel();
    _holdTimer = Timer(const Duration(milliseconds: 120), () {
      if (!mounted || _pointer != e.pointer || _ended) return;
      _holdTriggered = true;
      widget.onHoldStart?.call();
    });
  }

  void _onMove(PointerMoveEvent e) {
    if (_pointer != e.pointer || !_holdTriggered || _ended || widget.voiceLocked) return;
    final delta = e.position - _origin;
    widget.voiceDrag?.value = delta;
    if (delta.dy <= widget.lockThresholdY) {
      _ended = true;
      widget.onLock?.call();
    } else if (delta.dx <= widget.cancelThresholdX) {
      _ended = true;
      widget.onCancel?.call();
    }
  }

  void _onUpOrCancel(int pointer) {
    if (_pointer != pointer) return;
    _holdTimer?.cancel();
    _holdTimer = null;
    final wasHold = _holdTriggered;
    final alreadyEnded = _ended;
    _pointer = null;
    _holdTriggered = false;
    _ended = false;
    widget.voiceDrag?.value = Offset.zero;
    if (alreadyEnded) return;
    if (wasHold) {
      if (!widget.voiceLocked) widget.onRelease?.call();
    } else if (!widget.voiceActive) {
      if (widget.isTouch) {
        ScaffoldMessenger.of(context).showOnly(
          const SnackBar(
            duration: Duration(seconds: 2),
            content: Text('Hold to record, slide up to lock, let go to send'),
          ),
        );
      } else {
        widget.onTapDesktop?.call();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final holding = widget.voiceActive && !widget.voiceLocked;
    return Semantics(
      button: true,
      label: 'Record voice message',
      // Holding and sliding does not work with a screen reader: there a tap starts it, and Send ends it.
      onTap: widget.voiceActive ? null : widget.onTapDesktop,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onDown,
        onPointerMove: _onMove,
        onPointerUp: (e) => _onUpOrCancel(e.pointer),
        onPointerCancel: (e) => _onUpOrCancel(e.pointer),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: holding ? widget.size + 6 : widget.size,
          height: holding ? widget.size + 6 : widget.size,
          decoration: BoxDecoration(color: holding ? p.accent : Colors.transparent, shape: BoxShape.circle),
          alignment: Alignment.center,
          child: Icon(
            holding ? Icons.mic_rounded : Icons.mic_none_rounded,
            color: holding ? p.onAccent : p.muted,
            size: widget.compact ? 20 : 22,
          ),
        ),
      ),
    );
  }
}

/// The recording dot: steady when quiet, a little bigger while you speak.
class _RecDot extends StatelessWidget {
  const _RecDot({required this.level, required this.color});
  final double level;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final size = 8 + 6 * level;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 90),
      width: size,
      height: size,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

class _VoiceLockPill extends StatelessWidget {
  const _VoiceLockPill({required this.progress});
  final double progress;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final nearlyLocked = progress >= 0.7;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: nearlyLocked ? p.accent : p.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: nearlyLocked ? p.accent : p.line),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            nearlyLocked ? Icons.lock_rounded : Icons.lock_open_rounded,
            size: 18,
            color: nearlyLocked ? p.onAccent : p.ink,
          ),
          const SizedBox(height: 2),
          Icon(Icons.keyboard_arrow_up_rounded, size: 14, color: nearlyLocked ? p.onAccent : p.muted),
        ],
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({
    required this.agent,
    required this.onSuggestion,
    required this.usingDay,
    required this.onUseDay,
    required this.recent,
    required this.onOpen,
    required this.onAll,
  });
  final bool agent;
  final void Function(String) onSuggestion;
  final bool usingDay;
  final VoidCallback onUseDay;
  final List<ChatSummary> recent;
  final void Function(String id) onOpen;
  final VoidCallback onAll;

  /// What the agent can do here, by what the owner allows.
  static String _sees(AiAccess access) {
    final reads = [
      for (final a in aiAreas)
        if (access.reads(a.id)) a.title.toLowerCase(),
    ];
    final changes = aiAreas.any((a) => access.changes(a.id));
    return [
      if (reads.isEmpty)
        'It reads nothing in Ember now, but you can ask it anything else.'
      else
        'It can look at what you allow: ${reads.take(4).join(', ')}${reads.length > 4 ? ' and more' : ''}. '
            'Ask what is coming up.',
      if (changes) 'Tell it what to add: you see each change first, and nothing is saved until you tap Add.',
    ].join(' ');
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 28, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(child: EmberMascot(size: agent ? 58 : 52, showLabel: true)),
          const SizedBox(height: 16),
          Text(agent ? 'Ask Ember' : 'Ask anything', style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 6),
          Text(
            agent
                ? _sees(aiAccessOf(context.settings))
                : usingDay
                ? 'A general assistant that can also look at your data.'
                : 'A general assistant. It knows nothing about you unless you let it see your data.',
            style: TextStyle(color: p.muted, fontSize: 15, height: 1.4),
          ),
          const SizedBox(height: 20),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final q in agent ? agentSuggestions : chatSuggestions)
                AiPill(label: q, onTap: () => onSuggestion(q)),
            ],
          ),
          if (!agent && !usingDay) ...[
            const SizedBox(height: 16),
            AiPill(label: 'Let it see my data', icon: Icons.insights_rounded, onTap: onUseDay),
          ],
          if (recent.isNotEmpty) ...[
            const SizedBox(height: 28),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Recent',
                    style: TextStyle(color: p.muted, fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                ),
                TextButton(onPressed: onAll, child: const Text('See all')),
              ],
            ),
            for (final c in recent) ChatRow(chat: c, onTap: () => onOpen(c.id)),
          ],
        ],
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.turn,
    required this.currency,
    required this.onAction,
    required this.working,
    required this.onAll,
    required this.onUndo,
    required this.onCopy,
    required this.onKeep,
    this.onReport,
    this.answer,
    this.onAnswer,
    this.onRetry,
    this.museStyle = false,
  });
  final _Turn turn;

  /// Sends the question again; only on a failed answer that is the latest message.
  final VoidCallback? onRetry;

  /// What the owner said to this answer, and how to say it with a tap.
  final String? answer;
  final ValueChanged<String>? onAnswer;
  final String currency;
  final bool museStyle;
  final void Function(int index, bool add) onAction;

  /// Whether a card was tapped and is still being carried out.
  final bool Function(int index) working;
  final VoidCallback onAll;
  final void Function(int index) onUndo;
  final VoidCallback onCopy;

  /// Saves the answer as a note.
  final VoidCallback onKeep;

  /// Tells the makers what is wrong with the answer. Null while there is nobody to tell.
  final VoidCallback? onReport;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final mine = turn.role == 'user';
    final note = turn.role == 'note';
    final answered = turn.role == 'assistant' && !turn.error && (turn.text.isNotEmpty || turn.blocks.isNotEmpty);
    final style = TextStyle(
      color: turn.error
          ? p.danger
          : note
          ? p.muted
          : p.ink,
      fontSize: note ? 14 : 16,
      height: 1.45,
    );
    final looked = [for (final t in turn.tools) HubTools.labelFor(t)].where((s) => s.isNotEmpty).toSet().toList();
    final allable = [
      for (final i in turn.pending)
        if (!turn.actions[i].alone) i,
    ];
    return Padding(
      padding: EdgeInsets.only(top: mine ? 10 : 4, bottom: 4),
      child: Column(
        crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          if (looked.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  Icon(Icons.manage_search_rounded, size: 16, color: p.muted),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text('Looked at ${_list(looked)}', style: TextStyle(color: p.muted, fontSize: 12.5)),
                  ),
                ],
              ),
            ),
          if (turn.text.isNotEmpty)
            Container(
              constraints: const BoxConstraints(maxWidth: 560),
              padding: note
                  ? const EdgeInsets.symmetric(horizontal: 6, vertical: 4)
                  : const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
              decoration: note
                  ? null
                  : BoxDecoration(color: mine ? p.fill : p.raised, borderRadius: BorderRadius.circular(20)),
              child: answered ? SelectableText.rich(_markdown(p, style)) : SelectableText(turn.text, style: style),
            ),
          if (onRetry != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: AiPill(
                label: turn.error ? 'Try again' : 'Ask again',
                icon: Icons.refresh_rounded,
                onTap: onRetry!,
              ),
            ),
          if (turn.blocks.isNotEmpty)
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: AgentBlocks(
                key: ObjectKey(turn),
                blocks: turn.blocks,
                arriving: turn.arriving,
                onShown: () => turn.arriving = false,
                answer: answer,
                onAnswer: onAnswer,
              ),
            ),
          if (turn.off.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final a in aiAreas)
                    if (turn.off.contains(a.id))
                      AiPill(
                        label: 'Choose for ${a.title}',
                        icon: Icons.tune_rounded,
                        onTap: () => openAiAccess(context, area: a.id),
                      ),
                ],
              ),
            ),
          for (var i = 0; i < turn.actions.length; i++)
            _ActionCard(
              key: ValueKey('ai-card-$i'),
              action: turn.actions[i],
              currency: currency,
              museStyle: museStyle,
              state: turn.done[i],
              canUndo: turn.undo.containsKey(i),
              working: working(i) && !turn.actions[i].undoable,
              onAdd: () => onAction(i, true),
              onSkip: () => onAction(i, false),
              onUndo: () => onUndo(i),
            ),
          if (allable.length >= 2)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: AiPill(
                    label: allable.length == turn.pending.length
                        ? 'Add all ${allable.length}'
                        : 'Add the other ${allable.length}',
                    icon: Icons.done_all_rounded,
                    filled: true,
                    onTap: onAll,
                  ),
                ),
              ),
            ),
          if (answered)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _tool(p, 'Copy', Icons.copy_rounded, onCopy),
                  _tool(p, 'Save as note', Icons.note_add_outlined, onKeep),
                  if (onReport != null) _tool(p, 'Report this answer', Icons.flag_outlined, onReport!),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// A small button under an answer.
  static Widget _tool(Palette p, String name, IconData icon, VoidCallback onTap) => Tooltip(
    message: name,
    child: Semantics(
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Pressable(
          child: SizedBox.square(
            dimension: 44,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Icon(icon, size: 18, color: p.muted),
            ),
          ),
        ),
      ),
    ),
  );

  TextSpan _markdown(Palette p, TextStyle style) {
    final key = (style.color, style.fontSize, p.surface);
    if (turn.md == null || turn.mdKey != key) {
      turn.md = aiMarkdown(turn.text, base: style, codeBackground: p.surface);
      turn.mdKey = key;
    }
    return turn.md!;
  }

  static String _list(List<String> l) =>
      l.length == 1 ? l.first : '${l.sublist(0, l.length - 1).join(', ')} and ${l.last}';
}

/// The round arrow that brings back the newest message after scrolling up, as in WhatsApp.
class _JumpToLatest extends StatelessWidget {
  const _JumpToLatest({required this.visible, required this.onTap});
  final ValueListenable<bool> visible;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return ValueListenableBuilder<bool>(
      valueListenable: visible,
      builder: (context, show, _) => IgnorePointer(
        ignoring: !show,
        child: AnimatedOpacity(
          duration: Motion.swap,
          opacity: show ? 1 : 0,
          child: AnimatedScale(
            duration: Motion.swap,
            scale: show ? 1 : 0.8,
            child: Tooltip(
              message: 'Latest message',
              child: Material(
                color: p.surface,
                shape: CircleBorder(side: BorderSide(color: p.line)),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: onTap,
                  child: SizedBox.square(
                    dimension: 40,
                    child: Icon(Icons.keyboard_arrow_down_rounded, color: p.ink, size: 24),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// On the card of an app Ember makes: follows the build, then opens the app.
class _MadeAppLink extends StatelessWidget {
  const _MadeAppLink({required this.uid});
  final String uid;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: MadeBuilds.instance,
    builder: (context, _) {
      final job = MadeBuilds.instance.job(uid);
      final label = switch (job) {
        null => 'Open',
        MadeJob(stage: MadeStage.failed) => 'See why',
        MadeJob(change: true) => 'Changing…',
        _ => 'Building…',
      };
      return SwapFade(
        key: ValueKey(uid),
        alignment: Alignment.centerRight,
        child: AiPill(key: ValueKey(label), label: label, onTap: () => openMadeApp(context, uid)),
      );
    },
  );
}

/// One proposed change: what it is, what it changes, and the button that does it. Deletes are red.
class _ActionCard extends StatelessWidget {
  const _ActionCard({
    super.key,
    required this.action,
    required this.currency,
    required this.state,
    required this.canUndo,
    required this.onAdd,
    required this.onSkip,
    required this.onUndo,
    this.museStyle = false,
    this.working = false,
  });
  final bool working;
  final AgentAction action;
  final String currency;
  final bool museStyle;

  /// null while waiting, 'added' or 'skipped'.
  final String? state;
  final bool canUndo;
  final VoidCallback onAdd;
  final VoidCallback onSkip;
  final VoidCallback onUndo;

  static IconData icon(String type) => switch (type) {
    'expense' => Icons.arrow_outward_rounded,
    'income' => Icons.south_west_rounded,
    'note' => Icons.sticky_note_2_outlined,
    'edit_note' => Icons.edit_note_rounded,
    'edit_entry' => Icons.edit_outlined,
    'delete_entry' => Icons.delete_outline_rounded,
    'task' => Icons.check_circle_outline_rounded,
    'edit_task' => Icons.edit_calendar_rounded,
    'complete' => Icons.task_alt_rounded,
    'event' => Icons.event_outlined,
    'edit_event' => Icons.edit_calendar_rounded,
    'delete_event' || 'delete_task' => Icons.delete_outline_rounded,
    'bring_back' => Icons.restore_rounded,
    'shopping' => Icons.shopping_basket_outlined,
    'alarm' => Icons.alarm_rounded,
    'timer' => Icons.timer_outlined,
    'recurring' || 'edit_recurring' => Icons.autorenew_rounded,
    'saving' => Icons.savings_outlined,
    'purchase_goal' => Icons.shopping_bag_outlined,
    'budget_target' => Icons.speed_rounded,
    'work_day' => Icons.schedule_rounded,
    'space_date' => Icons.flag_outlined,
    'habit' => Icons.local_fire_department_outlined,
    'airpods' => Icons.headphones_rounded,
    'app' || 'app_record' => Icons.widgets_outlined,
    'connected_app' => Icons.power_outlined,
    'mail_draft' => Icons.mail_outline_rounded,
    'edit_app' => Icons.auto_awesome_rounded,
    _ => Icons.add_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final danger = action.destructive;
    final tint = danger ? p.danger : aiColor;
    final detail = action.detailIn(currency);
    final added = state == 'added';
    final madeApp = const {'app', 'edit_app'}.contains(action.type) ? action.fields['uid'] as String? : null;
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          action.label,
          style: TextStyle(
            color: danger ? p.danger : p.muted,
            fontSize: 12.5,
            fontWeight: danger ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
        const SizedBox(height: 1),
        Text(
          action.summaryIn(currency),
          style: TextStyle(
            fontWeight: FontWeight.w600,
            height: 1.3,
            decoration: danger && added ? TextDecoration.lineThrough : null,
            color: state == 'skipped' ? p.muted : p.ink,
          ),
        ),
        if (detail != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(detail, style: TextStyle(color: p.muted, fontSize: 13, height: 1.3)),
          ),
      ],
    );
    final Widget buttons = working && state == null
        ? const Padding(
            padding: EdgeInsets.all(11),
            child: SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.4)),
          )
        // Wraps, for the largest text on a small phone.
        : state != null
        ? Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (added && madeApp != null)
                _MadeAppLink(uid: madeApp)
              else
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (added) Icon(Icons.check_rounded, size: 18, color: danger ? p.muted : p.positive),
                    if (added) const SizedBox(width: 4),
                    Text(
                      added ? action.doneLabel : 'Skipped',
                      style: TextStyle(color: added && !danger ? p.positive : p.muted, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              if (canUndo)
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: TextButton(
                    onPressed: onUndo,
                    style: TextButton.styleFrom(minimumSize: const Size(56, 44)),
                    child: const Text('Undo'),
                  ),
                )
              else
                const SizedBox(width: 8),
            ],
          )
        : Wrap(
            alignment: WrapAlignment.end,
            spacing: 6,
            runSpacing: 6,
            children: [
              AiPill(label: 'Skip', onTap: onSkip),
              AiPill(label: action.verb, filled: true, color: danger ? p.danger : null, onTap: onAdd),
            ],
          );
    return Container(
      constraints: const BoxConstraints(maxWidth: 560),
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: danger && state == null ? Color.alphaBlend(p.danger.withValues(alpha: 0.07), p.surface) : p.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: danger && state == null ? p.danger.withValues(alpha: 0.35) : p.line),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          final glyph = AnimatedOpacity(
            duration: Motion.swap,
            curve: Motion.out,
            opacity: state == null ? 1 : 0.55,
            child: AppGlyph(icon: icon(action.type), color: tint, size: 40),
          );
          // On a phone the buttons sit under the text, so the text keeps the width.
          // A short line, or a card already answered, keeps everything on one row.
          final short = detail == null && action.summaryIn(currency).length <= (box.maxWidth < 360 ? 12 : 20);
          // At a large text size nothing fits beside the text, also not "Added" and Undo.
          final large = MediaQuery.textScalerOf(context).scale(10) > 13;
          if (box.maxWidth < 440 && (large || (!short && state == null))) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    glyph,
                    const SizedBox(width: 12),
                    Expanded(
                      child: Padding(padding: const EdgeInsets.only(top: 1), child: text),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Align(alignment: Alignment.centerRight, child: buttons),
              ],
            );
          }
          return Row(
            children: [
              glyph,
              const SizedBox(width: 12),
              Expanded(child: text),
              const SizedBox(width: 8),
              buttons,
            ],
          );
        },
      ),
    );
  }
}

/// The plus in Home's message bar: add something straight away, without typing it to Ember.
Future<void> showQuickAdd(BuildContext context) {
  HapticFeedback.selectionClick();
  Widget row(BuildContext sheet, IconData icon, String title, String subtitle, VoidCallback go) => ListTile(
    leading: Icon(icon),
    title: Text(title),
    subtitle: Text(subtitle),
    onTap: () {
      Navigator.pop(sheet);
      go();
    },
  );
  return showSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            row(sheet, Icons.check_circle_outline_rounded, 'Task', 'Add to your to-do list', () {
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ListsPage(initial: ListsView.todo)));
            }),
            row(sheet, Icons.arrow_outward_rounded, 'Expense or income', 'Log money in or out', () {
              editEntry(context);
            }),
            row(sheet, Icons.event_outlined, 'Event', 'Put something in your calendar', () {
              final now = DateTime.now();
              openEventEditor(context, start: DateTime(now.year, now.month, now.day, now.hour + 1));
            }),
            row(sheet, Icons.sticky_note_2_outlined, 'Note', 'Write something down', () => openNote(context)),
            if (context.settingsOnce.aiEnabled)
              row(
                sheet,
                Icons.widgets_outlined,
                'App',
                'Describe an app and Ember builds it',
                () => newMadeApp(context),
              ),
          ],
        ),
      ),
    ),
  );
}
