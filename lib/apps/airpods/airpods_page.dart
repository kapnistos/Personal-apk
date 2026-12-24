import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/motion.dart';
import '../../core/press.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'aap.dart';
import 'airpods_link.dart';

const airPodsColor = Color(0xFF6B7A8F);

/// AirPods controls, without the separate LibrePods app: battery, where each bud is, listening mode,
/// conversation awareness, press and hold, microphone and the rest the AirPods report.
class AirPodsPage extends StatefulWidget {
  const AirPodsPage({super.key, this.controller});

  /// For tests. Defaults to the app-wide controller.
  final AirPodsController? controller;

  @override
  State<AirPodsPage> createState() => _AirPodsPageState();
}

class _AirPodsPageState extends State<AirPodsPage> with WidgetsBindingObserver {
  late final AirPodsController c = widget.controller ?? AirPodsController.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    c.start();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from system settings: Bluetooth or the permission may have changed.
    if (state == AppLifecycleState.resumed && c.supported) c.refresh().catchError((_) {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => Scaffold(
        appBar: HubBar(
          title: Text(c.connected ? c.name : 'AirPods'),
          actions: [
            if (c.connected)
              IconButton(
                tooltip: 'More',
                icon: const Icon(Icons.more_horiz_rounded),
                onPressed: () => _deviceSheet(context),
              ),
          ],
        ),
        body: ContentWidth(
          child: c.connected ? _Controls(c: c) : _NotConnected(c: c),
        ),
      ),
    );
  }

  Future<void> _deviceSheet(BuildContext context) async {
    final picked = await showSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Rename'),
              onTap: () => Navigator.pop(context, 'rename'),
            ),
            if (c.paired.length > 1)
              ListTile(
                leading: const Icon(Icons.swap_horiz_rounded),
                title: const Text('Use other AirPods'),
                onTap: () => Navigator.pop(context, 'switch'),
              ),
            ListTile(
              leading: const Icon(Icons.link_off_rounded),
              title: const Text('Stop controlling these AirPods'),
              subtitle: const Text('They stay paired for sound'),
              onTap: () => Navigator.pop(context, 'forget'),
            ),
          ],
        ),
      ),
    );
    if (!context.mounted) return;
    switch (picked) {
      case 'rename':
        await _rename(context);
      case 'switch':
        await c.forget();
      case 'forget':
        await c.forget();
    }
  }

  Future<void> _rename(BuildContext context) async {
    final ctl = TextEditingController(text: c.name);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rename AirPods'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: ctl,
              autofocus: true,
              maxLength: 32,
              textCapitalization: TextCapitalization.words,
              onSubmitted: (v) => Navigator.pop(context, v),
            ),
            Text(
              'Android shows the new name after you pair them again.',
              style: TextStyle(fontSize: 13, color: Palette.of(context).muted),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, ctl.text), child: const Text('Rename')),
        ],
      ),
    );
    ctl.dispose();
    final n = name?.trim() ?? '';
    if (n.isEmpty || n == c.name) return;
    await c.rename(n);
  }
}

// --- Connected -------------------------------------------------------------------------------------------

class _Controls extends StatelessWidget {
  const _Controls({required this.c});
  final AirPodsController c;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final mode = c.mode;
    final allowOff = !c.has(Ctl.allowOff) || c.isOn(Ctl.allowOff);
    final modes = [
      if (allowOff) ListeningMode.off,
      ListeningMode.noiseCancellation,
      ListeningMode.transparency,
      ListeningMode.adaptive,
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
      children: [
        _BatteryCard(c: c),
        const GroupLabel('Listening mode'),
        _ModePicker(modes: modes, value: mode, onChanged: c.setMode),
        if (mode == ListeningMode.adaptive && c.has(Ctl.adaptiveStrength)) ...[
          const SizedBox(height: 10),
          _SliderRow(
            label: 'Adaptive',
            left: 'More noise',
            right: 'Less noise',
            value: c.value(Ctl.adaptiveStrength).clamp(0, 100).toDouble(),
            onChanged: (v) => c.setControl(Ctl.adaptiveStrength, [v.round()]),
          ),
        ],
        if (c.speaking)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text('You are talking, so voices come through.', style: TextStyle(fontSize: 13.5, color: p.muted)),
          ),
        const GroupLabel('Everyday'),
        GroupCard(
          children: [
            _Switch(
              title: 'Pause when you take one out',
              subtitle: 'Plays again when you put it back',
              value: c.autoPause,
              onChanged: c.setAutoPause,
            ),
            if (c.has(Ctl.conversation))
              _Switch(
                title: 'Conversation awareness',
                subtitle: 'Lowers media and lets voices in when you speak',
                value: c.isOn(Ctl.conversation),
                onChanged: (v) => c.setOn(Ctl.conversation, v),
              ),
            if (c.has(Ctl.adaptiveVolume))
              _Switch(
                title: 'Personalised volume',
                value: c.isOn(Ctl.adaptiveVolume),
                onChanged: (v) => c.setOn(Ctl.adaptiveVolume, v),
              ),
            if (c.has(Ctl.sleepDetection))
              _Switch(
                title: 'Pause when you fall asleep',
                value: c.isOn(Ctl.sleepDetection),
                onChanged: (v) => c.setOn(Ctl.sleepDetection, v),
              ),
            if (c.has(Ctl.earDetection))
              _Switch(
                title: 'Automatic ear detection',
                subtitle: 'Sends sound to the speaker when no AirPod is in',
                value: c.isOn(Ctl.earDetection),
                onChanged: (v) => c.setOn(Ctl.earDetection, v),
              ),
          ],
        ),
        const GroupLabel('Press and hold switches between'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final m in ListeningMode.values)
              FilterChip(
                label: Text(m.label),
                selected: c.cycle.contains(m),
                onSelected: (_) async {
                  if (!await c.toggleCycle(m) && context.mounted) {
                    ScaffoldMessenger.of(context)
                      ..removeCurrentSnackBar()
                      ..showSnackBar(const SnackBar(content: Text('Keep at least two modes.')));
                  }
                },
              ),
          ],
        ),
        const GroupLabel('More'),
        GroupCard(
          children: [
            if (c.has(Ctl.allowOff))
              _Switch(
                title: 'Allow Off mode',
                subtitle: 'Off lets loud sounds through unreduced',
                value: c.isOn(Ctl.allowOff),
                onChanged: (v) => c.setOn(Ctl.allowOff, v),
              ),
            if (c.has(Ctl.oneBudAnc))
              _Switch(
                title: 'Noise cancellation with one AirPod',
                value: c.isOn(Ctl.oneBudAnc),
                onChanged: (v) => c.setOn(Ctl.oneBudAnc, v),
              ),
            if (c.has(Ctl.volumeSwipe))
              _Switch(
                title: 'Swipe for volume',
                value: c.isOn(Ctl.volumeSwipe),
                onChanged: (v) => c.setOn(Ctl.volumeSwipe, v),
              ),
            if (c.has(Ctl.caseTone))
              _Switch(
                title: 'Charging case sounds',
                value: c.isOn(Ctl.caseTone),
                onChanged: (v) => c.setOn(Ctl.caseTone, v),
              ),
            _Choice(
              title: 'Microphone',
              value: c.value(Ctl.micMode),
              options: const [(0, 'Automatic'), (2, 'Left'), (1, 'Right')],
              onChanged: (v) => c.setControl(Ctl.micMode, [v]),
            ),
            if (c.has(Ctl.pressSpeed))
              _Choice(
                title: 'Press speed',
                value: c.value(Ctl.pressSpeed),
                options: const [(0, 'Default'), (1, 'Slower'), (2, 'Slowest')],
                onChanged: (v) => c.setControl(Ctl.pressSpeed, [v]),
              ),
            if (c.has(Ctl.holdDuration))
              _Choice(
                title: 'Press and hold duration',
                value: c.value(Ctl.holdDuration),
                options: const [(0, 'Default'), (1, 'Shorter'), (2, 'Shortest')],
                onChanged: (v) => c.setControl(Ctl.holdDuration, [v]),
              ),
          ],
        ),
        const GroupLabel('When Ember is closed'),
        GroupCard(
          children: [
            _Switch(
              title: 'Stay connected',
              subtitle: 'Keeps pausing and battery working, with a quiet notification',
              value: c.background,
              onChanged: c.setBackground,
            ),
          ],
        ),
        if (c.info != null) ...[
          const GroupLabel('About'),
          GroupCard(
            children: [
              _Info('Model', c.info!.model),
              _Info('Firmware', c.info!.firmware),
              _Info('Serial number', c.info!.serial, copy: true),
            ],
          ),
        ],
      ],
    );
  }
}

class _BatteryCard extends StatelessWidget {
  const _BatteryCard({required this.c});
  final AirPodsController c;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final headset = c.battery[BudPart.headset];
    final cells = headset != null
        ? [_Cell('Battery', headset, null)]
        : [
            _Cell('Left', c.battery[BudPart.left], c.left),
            _Cell('Right', c.battery[BudPart.right], c.right),
            _Cell('Case', c.battery[BudPart.caseBox], null),
          ];
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 18, 8, 16),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.line),
      ),
      child: Row(
        children: [
          for (final cell in cells)
            Expanded(
              child: Semantics(
                label: [
                  '${cell.label} ${cell.level == null ? 'unknown' : '${cell.level!.percent} percent'}',
                  if (cell.state.trim().isNotEmpty) cell.state,
                ].join(', '),
                excludeSemantics: true,
                child: Column(
                  children: [
                    Text(
                      cell.label,
                      style: TextStyle(fontSize: 13, color: p.muted, fontWeight: FontWeight.w500),
                    ),
                    const SizedBox(height: 6),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        cell.level == null ? '–' : '${cell.level!.percent}%',
                        style: numeralStyle(26, color: cell.level?.lastSeen == true ? p.muted : p.ink),
                      ),
                    ),
                    const SizedBox(height: 8),
                    _Bar(level: cell.level, color: p),
                    const SizedBox(height: 6),
                    Text(
                      cell.state,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12.5, color: p.muted),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Cell {
  const _Cell(this.label, this.level, this.place);
  final String label;
  final BatteryLevel? level;
  final PodPlace? place;

  String get state => level?.charging == true
      ? 'Charging'
      : level?.lastSeen == true
      ? 'Last seen'
      : place?.label ?? ' ';
}

class _Bar extends StatelessWidget {
  const _Bar({required this.level, required this.color});
  final BatteryLevel? level;
  final Palette color;

  @override
  Widget build(BuildContext context) {
    final v = (level?.percent ?? 0) / 100;
    final low = level != null && level!.percent <= 20 && !level!.charging;
    return SizedBox(
      width: 56,
      height: 4,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(2),
        child: LinearProgressIndicator(
          value: v,
          backgroundColor: color.raised,
          color: low ? color.danger : (level?.charging == true ? color.positive : color.ink),
        ),
      ),
    );
  }
}

class _ModePicker extends StatelessWidget {
  const _ModePicker({required this.modes, required this.value, required this.onChanged});
  final List<ListeningMode> modes;
  final ListeningMode? value;
  final ValueChanged<ListeningMode> onChanged;

  static IconData icon(ListeningMode m) => switch (m) {
    ListeningMode.off => Icons.hearing_disabled_outlined,
    ListeningMode.noiseCancellation => Icons.headphones_rounded,
    ListeningMode.transparency => Icons.hearing_rounded,
    ListeningMode.adaptive => Icons.auto_awesome_outlined,
  };

  static String short(ListeningMode m) => switch (m) {
    ListeningMode.noiseCancellation => 'Noise cancel',
    _ => m.label,
  };

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Row(
      children: [
        for (final (i, m) in modes.indexed) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(
            child: Semantics(
              button: true,
              selected: m == value,
              label: m.label,
              excludeSemantics: true,
              child: Press(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    if (m == value) return;
                    HapticFeedback.selectionClick();
                    onChanged(m);
                  },
                  child: AnimatedContainer(
                    duration: Motion.swap,
                    curve: Motion.out,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    decoration: BoxDecoration(
                      color: m == value ? p.ink : p.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: m == value ? p.ink : p.line),
                    ),
                    child: Column(
                      children: [
                        Icon(icon(m), size: 22, color: m == value ? p.background : p.ink),
                        const SizedBox(height: 6),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          // Shrinks a long word on narrow phones instead of cutting it.
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              short(m),
                              maxLines: 1,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                color: m == value ? p.background : p.ink,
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
        ],
      ],
    );
  }
}

class _SliderRow extends StatefulWidget {
  const _SliderRow({
    required this.label,
    required this.left,
    required this.right,
    required this.value,
    required this.onChanged,
  });
  final String label;
  final String left;
  final String right;
  final double value;
  final ValueChanged<double> onChanged;

  @override
  State<_SliderRow> createState() => _SliderRowState();
}

class _SliderRowState extends State<_SliderRow> {
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Column(
      children: [
        Slider(
          value: _drag ?? widget.value,
          max: 100,
          semanticFormatterCallback: (v) => '${widget.label} ${v.round()}',
          onChanged: (v) => setState(() => _drag = v),
          // Only the final value goes to the AirPods, not every step of the drag.
          onChangeEnd: (v) {
            setState(() => _drag = null);
            widget.onChanged(v);
          },
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(widget.left, style: TextStyle(fontSize: 12.5, color: p.muted)),
              Text(widget.right, style: TextStyle(fontSize: 12.5, color: p.muted)),
            ],
          ),
        ),
      ],
    );
  }
}

class _Switch extends StatelessWidget {
  const _Switch({required this.title, this.subtitle, required this.value, required this.onChanged});
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => SwitchListTile(
    title: Text(title),
    subtitle: subtitle == null ? null : Text(subtitle!),
    value: value,
    onChanged: onChanged,
  );
}

class _Choice extends StatelessWidget {
  const _Choice({required this.title, required this.value, required this.options, required this.onChanged});
  final String title;
  final int value;
  final List<(int, String)> options;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final label = options.where((o) => o.$1 == value).map((o) => o.$2).firstOrNull ?? options.first.$2;
    return ListTile(
      title: Text(title),
      trailing: Text(label, style: TextStyle(color: Palette.of(context).muted, fontSize: 14.5)),
      onTap: () async {
        final v = await showSheet<int>(
          context: context,
          showDragHandle: true,
          builder: (context) => SafeArea(
            child: RadioGroup<int>(
              groupValue: value,
              onChanged: (v) => Navigator.pop(context, v),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [for (final (v, l) in options) RadioListTile<int>(value: v, title: Text(l))],
              ),
            ),
          ),
        );
        if (v != null && v != value) onChanged(v);
      },
    );
  }
}

class _Info extends StatelessWidget {
  const _Info(this.label, this.value, {this.copy = false});
  final String label;
  final String value;
  final bool copy;

  @override
  Widget build(BuildContext context) => ListTile(
    title: Text(label),
    trailing: Text(value, style: TextStyle(color: Palette.of(context).muted, fontSize: 14.5)),
    onLongPress: copy ? () => Clipboard.setData(ClipboardData(text: value)) : null,
  );
}

// --- Not connected ---------------------------------------------------------------------------------------

class _NotConnected extends StatelessWidget {
  const _NotConnected({required this.c});
  final AirPodsController c;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget note(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(4, 14, 4, 0),
      child: Text(text, style: TextStyle(fontSize: 13.5, height: 1.4, color: p.muted)),
    );
    final body = switch (c.link) {
      LinkState.unsupported => [
        const EmptyState(
          icon: Icons.headphones_rounded,
          title: 'AirPods controls are on your phone',
          message:
              'Windows has no way for apps to open the AirPods control channel. Open Ember on your Android '
              'phone to change modes and see the battery.',
        ),
      ],
      LinkState.noPermission => [
        EmptyState(
          icon: Icons.bluetooth_rounded,
          title: 'Allow Bluetooth',
          message: 'Ember needs the Nearby devices permission to talk to your AirPods.',
          action: FilledButton(onPressed: c.allowBluetooth, child: const Text('Allow')),
        ),
      ],
      LinkState.bluetoothOff => [
        const EmptyState(
          icon: Icons.bluetooth_disabled_rounded,
          title: 'Bluetooth is off',
          message: 'Turn on Bluetooth and connect your AirPods, then come back.',
        ),
      ],
      LinkState.connecting => [
        const SizedBox(height: 80),
        const Center(child: CircularProgressIndicator()),
        const SizedBox(height: 16),
        Center(
          child: Text('Connecting to ${c.name}…', style: TextStyle(color: p.muted)),
        ),
      ],
      LinkState.failed || LinkState.idle || LinkState.connected => [
        if (c.link == LinkState.failed) ...[
          Text(
            "Couldn't connect",
            style: TextStyle(fontFamily: display, fontSize: 22, color: p.ink),
          ),
          const SizedBox(height: 6),
          Text(c.error ?? 'The AirPods did not answer.', style: TextStyle(color: p.muted)),
          note(
            'Check that the AirPods are out of the case and playing to this phone, and that the LibrePods app '
            'is closed (only one app can hold the channel). On Android 16 and older, some phones only allow '
            'this channel with root and the LibrePods Xposed module.',
          ),
        ],
        GroupLabel(c.paired.isEmpty ? 'No AirPods paired' : 'Your AirPods'),
        if (c.paired.isEmpty)
          note('Pair your AirPods in Android Bluetooth settings first. Ember then finds them here.')
        else
          GroupCard(
            children: [
              for (final d in c.paired)
                ListTile(
                  leading: const RowIcon(Icons.headphones_rounded),
                  title: Text(d.name),
                  subtitle: Text(d.connected ? 'Connected for sound' : 'Paired'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => c.connect(d.address),
                ),
            ],
          ),
      ],
    };
    return RefreshIndicator(
      onRefresh: c.refresh,
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: body),
    );
  }
}
