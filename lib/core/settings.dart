import 'package:flutter/material.dart';

import '../apps/weather/weather_service.dart';
import 'db/database.dart';
import 'finance/own_transfers.dart';
import 'format.dart';
import 'sync/sync_service.dart';

enum TempUnit { celsius, fahrenheit }

/// The raw key for Settings → Privacy → AI help. "off" hides every AI button, the AI tab and Home's ask bar.
const aiEnabledKey = 'ai.enabled';

/// The raw key for hiding all formatted monetary amounts across the app.
const hideAmountsKey = 'privacy.hideAmounts';

/// Whether AI help shows anywhere, for code that has no [BuildContext] (the app list). Widgets read
/// [AppSettings.aiEnabled] instead, so they redraw when it changes.
bool aiFeaturesOn = true;

/// User preferences, persisted in the local database.
class AppSettings extends ChangeNotifier {
  AppSettings(this._db);

  final AppDatabase _db;

  /// The database these settings live in.
  AppDatabase get database => _db;

  ThemeMode themeMode = ThemeMode.system;
  TempUnit tempUnit = TempUnit.celsius;
  String currency = 'EUR';
  String name = '';
  String googleWeatherKey = '';

  /// off, server or client
  String syncMode = 'off';
  String syncUrl = '';
  String syncToken = '';

  Map<String, String> _raw = {};

  /// Small values other parts of the app keep (news topics, vacation days, flags).
  String? raw(String key) => _raw[key];

  /// Whether AI help is switched on (Settings → Privacy → AI help). On unless the owner turned it off.
  bool get aiEnabled => _raw[aiEnabledKey] != 'off';

  /// Whether monetary amounts across Wallet and Home are masked as `••••`.
  bool get hideAmounts => _raw[hideAmountsKey] == 'on';

  /// Whether transfers between the person's own accounts are left out of income and spending.
  bool get leaveOutOwnTransfers => _raw[ownTransfersKey] != 'off';

  Future<void> setLeaveOutOwnTransfers(bool value) => setRaw(ownTransfersKey, value ? 'on' : 'off');

  OwnTransferWatcher? _transfers;

  /// Finds transfers between the person's accounts across all their transactions, and redraws
  /// whatever shows totals when that changes. The app calls this once it has started.
  void watchOwnTransfers() => (_transfers ??= OwnTransferWatcher(_db, notifyListeners)).start();

  /// The same, but as soon as something works out a total. The app calls this before its first screen.
  void watchOwnTransfersWhenAsked() => (_transfers ??= OwnTransferWatcher(_db, notifyListeners)).whenAsked();

  /// Persists [hideAmounts] and updates the global formatter immediately.
  Future<void> setHideAmounts(bool value) => setRaw(hideAmountsKey, value ? 'on' : 'off');

  /// Saves a small value. Pass [quiet] for caches nobody needs to redraw for.
  Future<void> setRaw(String key, String value, {bool quiet = false}) async {
    if (_raw[key] == value) return;
    _raw[key] = value;
    if (key == aiEnabledKey) aiFeaturesOn = value != 'off';
    if (key == hideAmountsKey) hideMoneyAmounts = value == 'on';
    if (key == ownTransfersKey) excludeOwnTransfers = value != 'off';
    if (!quiet) notifyListeners();
    await _db.writeSetting(key, value);
    if (key == ownNamesKey) await refreshOwnTransfers(_db).then((_) => notifyListeners());
  }

  Future<void> load() async {
    final s = await _db.readSettings();
    _raw = Map.of(s);
    aiFeaturesOn = s[aiEnabledKey] != 'off';
    hideMoneyAmounts = s[hideAmountsKey] == 'on';
    excludeOwnTransfers = s[ownTransfersKey] != 'off';
    themeMode = ThemeMode.values.asNameMap()[s['themeMode']] ?? ThemeMode.system;
    tempUnit = TempUnit.values.asNameMap()[s['tempUnit']] ?? TempUnit.celsius;
    currency = s['currency'] ?? 'EUR';
    name = s['name'] ?? '';
    googleWeatherKey = s['googleWeatherKey'] ?? '';
    WeatherService.instance.googleKey = googleWeatherKey;
    syncMode = s['syncMode'] ?? 'off';
    syncUrl = s['syncUrl'] ?? '';
    syncToken = s['syncToken'] ?? '';
  }

  /// Reads everything again after the database changed under the app (an import), and redraws.
  Future<void> reload() async {
    await load();
    notifyListeners();
  }

  Future<void> setSync({required String mode, String? url, String? token}) async {
    syncMode = mode;
    if (url != null) syncUrl = url.trim();
    if (token != null) syncToken = token.trim();
    notifyListeners();
    await _db.writeSetting('syncMode', syncMode);
    await _db.writeSetting('syncUrl', syncUrl);
    await _db.writeSetting('syncToken', syncToken);
    await SyncService.instance.configure(_db, mode: syncMode, url: syncUrl, token: syncToken);
  }

  Future<void> startSync() => SyncService.instance.configure(_db, mode: syncMode, url: syncUrl, token: syncToken);

  Future<void> setThemeMode(ThemeMode value) => _set('themeMode', value.name, () => themeMode = value);
  Future<void> setTempUnit(TempUnit value) => _set('tempUnit', value.name, () => tempUnit = value);
  Future<void> setCurrency(String value) => _set('currency', value, () => currency = value);
  Future<void> setGoogleWeatherKey(String value) => _set('googleWeatherKey', value.trim(), () {
    googleWeatherKey = value.trim();
    WeatherService.instance.googleKey = googleWeatherKey;
  });
  Future<void> setName(String value) => _set('name', value.trim(), () => name = value.trim());

  Future<void> _set(String key, String value, VoidCallback apply) async {
    apply();
    notifyListeners();
    await _db.writeSetting(key, value);
  }
}

/// Makes the database and settings reachable from any widget.
///
/// Widgets that read [HubContext.settings] in build redraw when a setting
/// changes; reading [HubContext.db] never causes a redraw.
class Hub extends InheritedNotifier<AppSettings> {
  const Hub({super.key, required this.db, required this.settings, required super.child})
    : _missed = 0,
      super(notifier: settings);

  const Hub._part({
    required this.db,
    required this.settings,
    required this._missed,
    required bool shown,
    required super.child,
  }) : super(notifier: shown ? settings : null);

  final AppDatabase db;
  final AppSettings settings;

  /// How many changes came while this part was out of sight, as of when it was last shown.
  final int _missed;

  static Hub of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<Hub>()!;

  @override
  bool updateShouldNotify(Hub oldWidget) => settings != oldWidget.settings || _missed != oldWidget._missed;
}

/// A part of the app that stays alive out of sight, such as a tab that is not open. A changed setting redraws it
/// when it is shown again, not while nobody sees it.
class HubWhenShown extends StatefulWidget {
  const HubWhenShown({super.key, required this.shown, required this.child});
  final bool shown;
  final Widget child;

  @override
  State<HubWhenShown> createState() => _HubWhenShownState();
}

class _HubWhenShownState extends State<HubWhenShown> {
  late Hub _hub;
  AppSettings? _settings;
  int _changes = 0;
  int _seen = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _hub = context.getInheritedWidgetOfExactType<Hub>()!;
    if (_hub.settings == _settings) return;
    _settings?.removeListener(_changed);
    _settings = _hub.settings..addListener(_changed);
  }

  void _changed() {
    if (!widget.shown) _changes++;
  }

  @override
  void dispose() {
    _settings?.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.shown) _seen = _changes;
    return Hub._part(db: _hub.db, settings: _hub.settings, missed: _seen, shown: widget.shown, child: widget.child);
  }
}

extension HubContext on BuildContext {
  AppDatabase get db => getInheritedWidgetOfExactType<Hub>()!.db;
  AppSettings get settings => Hub.of(this).settings;

  /// The settings without subscribing to their changes: for initState, callbacks and dispose.
  AppSettings get settingsOnce => getInheritedWidgetOfExactType<Hub>()!.settings;
}
