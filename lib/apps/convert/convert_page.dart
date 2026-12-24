import 'package:drift/drift.dart' show Variable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../core/db/database.dart';
import '../../core/finance/fx.dart';
import '../../core/format.dart' show daysBetween, friendlyDay;
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'units.dart';

const convertColor = Color(0xFF5B7F3A);

/// The currencies offered first; any ECB currency works.
const _popular = [
  'EUR',
  'USD',
  'GBP',
  'CHF',
  'JPY',
  'PLN',
  'SEK',
  'NOK',
  'DKK',
  'CZK',
  'HUF',
  'TRY',
  'CNY',
  'CAD',
  'AUD',
];

/// Currency (ECB reference rates, kept offline) and unit conversion.
class ConvertPage extends StatefulWidget {
  const ConvertPage({super.key});

  @override
  State<ConvertPage> createState() => _ConvertPageState();
}

class _ConvertPageState extends State<ConvertPage> {
  final _amount = TextEditingController(text: '1');
  String _kind = 'currency';
  String _from = 'EUR';
  String _to = 'USD';
  Map<String, double> _rates = const {'EUR': 1};
  String? _ratesDay;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final s = context.settingsOnce;
    final saved = s.raw('convert.last')?.split('|');
    if (saved != null && saved.length == 3) {
      _kind = saved[0];
      _from = saved[1];
      _to = saved[2];
      if (_kind != 'currency' && !unitKinds.any((k) => k.id == _kind)) _kind = 'currency';
    }
    _loadRates(context.db);
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  /// When this last asked for newer rates, so a bank holiday does not mean a request at every visit.
  static DateTime? _asked;

  Future<void> _loadRates(AppDatabase db, {bool refresh = false}) async {
    final fx = EcbRates(db);
    if (refresh) setState(() => _loading = true);
    String? error;
    try {
      // What is already on the device first: converting must not wait for the internet.
      await _readRates(db, await fx.newestDay());
      final now = DateTime.now();
      final waited = _asked == null || now.difference(_asked!).abs() > const Duration(hours: 1);
      if (refresh || _ratesDay == null || (ratesAreOld(_ratesDay, now) && waited)) {
        if (mounted) setState(() => _loading = true);
        try {
          await fx.refresh(daily: true).timeout(const Duration(seconds: 20));
          _asked = now;
          await _readRates(db, await fx.newestDay());
        } catch (_) {
          error = _ratesDay == null ? 'No rates yet. Connect to the internet once.' : 'Offline: showing the last rates.';
        }
      }
    } catch (_) {
      error = 'Rates are not available right now.';
    }
    if (mounted) {
      setState(() {
        _loading = false;
        _error = error;
      });
    }
  }

  Future<void> _readRates(AppDatabase db, String? day) async {
    if (day == null) return;
    final rows = await db
        .customSelect('SELECT currency, rate FROM fx_rates WHERE day = ?', variables: [Variable(day)])
        .get();
    if (!mounted) return;
    setState(() {
      _rates = {'EUR': 1, for (final r in rows) r.read<String>('currency'): r.read<double>('rate')};
      _ratesDay = day;
    });
  }

  /// "1 EUR = 1.0842 USD · 1 USD = 0.922339 EUR", to do the next one in your head.
  String? get _rateLine {
    final a = _rates[_from], b = _rates[_to];
    if (_kind != 'currency' || a == null || b == null || _from == _to) return null;
    return '1 $_from = ${tidyNumber(convertCurrency(1, a, b))} $_to · '
        '1 $_to = ${tidyNumber(convertCurrency(1, b, a))} $_from';
  }

  static String _dayName(String day) {
    final d = DateTime.parse(day);
    final ago = -daysBetween(DateTime.now(), d);
    // "Thursday" could be mistaken for the coming one.
    return ago >= 0 && ago < 2 ? friendlyDay(d).toLowerCase() : DateFormat('EEE d MMM').format(d);
  }

  void _remember() => context.settingsOnce.setRaw('convert.last', '$_kind|$_from|$_to', quiet: true);

  void _setKind(String k) {
    setState(() {
      _kind = k;
      if (k == 'currency') {
        _from = 'EUR';
        _to = 'USD';
      } else {
        final units = unitKinds.firstWhere((u) => u.id == k).units;
        _from = units[0].id;
        _to = units[1].id;
      }
    });
    _remember();
  }

  List<(String, String)> get _choices {
    if (_kind == 'currency') {
      final all = {..._popular.where(_rates.containsKey), ...(_rates.keys.toList()..sort())};
      return [for (final c in all) (c, c)];
    }
    return [for (final u in unitKinds.firstWhere((k) => k.id == _kind).units) (u.id, u.name)];
  }

  double? get _result {
    final v = parseAmount(_amount.text);
    if (v == null) return null;
    if (_kind == 'currency') {
      final a = _rates[_from], b = _rates[_to];
      if (a == null || b == null) return null;
      return convertCurrency(v, a, b);
    }
    return convertUnit(unitKinds.firstWhere((k) => k.id == _kind), _from, _to, v);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final choices = _choices;
    final ids = {for (final c in choices) c.$1};
    // Until the rates arrive only the euro is known; the saved pair stays and shows once they do.
    final from = ids.contains(_from) ? _from : choices.first.$1;
    final to = ids.contains(_to) ? _to : (choices.length > 1 ? choices[1].$1 : choices.first.$1);
    final result = _result;
    return Scaffold(
      appBar: HubBar(
        title: const Text('Convert'),
        actions: [
          if (_kind == 'currency')
            IconButton(
              tooltip: 'Refresh rates',
              onPressed: _loading ? null : () => _loadRates(context.db, refresh: true),
              icon: const Icon(Icons.refresh_rounded),
            ),
        ],
      ),
      body: ContentWidth(
        maxWidth: 960,
        child: LayoutBuilder(
          builder: (context, box) {
            final wide = box.maxWidth >= 760;
            final amountField = TextField(
              controller: _amount,
              keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,\s-]'))],
              style: numeralStyle(40),
              decoration: const InputDecoration(border: InputBorder.none, hintText: '0'),
              onChanged: (_) => setState(() {}),
            );
            final fromPicker = _Picker(
              value: from,
              choices: choices,
              onChanged: (v) {
                setState(() => _from = v);
                _remember();
              },
            );
            final toPicker = _Picker(
              value: to,
              choices: choices,
              onChanged: (v) {
                setState(() => _to = v);
                _remember();
              },
            );
            final swapButton = Press(
              child: IconButton(
                tooltip: 'Swap',
                onPressed: () {
                  HapticFeedback.selectionClick();
                  setState(() {
                    final t = _from;
                    _from = _to;
                    _to = t;
                  });
                  _remember();
                },
                icon: Icon(wide ? Icons.swap_horiz_rounded : Icons.swap_vert_rounded),
              ),
            );
            final resultText = SelectableText(
              result == null ? '–' : tidyNumber(result),
              style: numeralStyle(44, color: p.accent),
            );
            return ListView(
              primary: true,
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 140),
              children: [
                SizedBox(
                  height: 40,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final (id, name) in [('currency', 'Currency'), for (final k in unitKinds) (k.id, k.name)])
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ChoiceChip(
                              label: Text(name),
                              selected: _kind == id,
                              onSelected: (_) => _setKind(id),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                if (wide)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Card(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [fromPicker, const SizedBox(height: 16), amountField],
                            ),
                          ),
                        ),
                      ),
                      Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: swapButton),
                      Expanded(
                        child: Card(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                toPicker,
                                const SizedBox(height: 16),
                                Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: resultText),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  )
                else ...[
                  amountField,
                  fromPicker,
                  Center(child: swapButton),
                  toPicker,
                  const SizedBox(height: 16),
                  resultText,
                ],
                const SizedBox(height: 12),
                if (_rateLine case final line?) ...[
                  Text(line, style: TextStyle(color: p.ink, fontSize: 14.5)),
                  const SizedBox(height: 4),
                ],
                if (_kind == 'currency')
                  Text(
                    [
                      if (_loading) 'Getting today\'s rates…',
                      if (!_loading && _ratesDay != null) 'ECB reference rates of ${_dayName(_ratesDay!)}',
                      ?_error,
                    ].join(' · '),
                    style: TextStyle(color: p.muted, fontSize: 13),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _Picker extends StatelessWidget {
  const _Picker({required this.value, required this.choices, required this.onChanged});
  final String value;
  final List<(String, String)> choices;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    if (choices.isEmpty) return const SizedBox.shrink();
    return DropdownButtonFormField<String>(
      key: ValueKey(value),
      initialValue: value,
      isExpanded: true,
      decoration: const InputDecoration(),
      items: [for (final (id, name) in choices) DropdownMenuItem(value: id, child: Text(name))],
      onChanged: (v) {
        if (v != null) onChanged(v);
      },
    );
  }
}
