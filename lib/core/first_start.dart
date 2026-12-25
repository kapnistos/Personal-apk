import 'package:drift/drift.dart' show Variable;

import '../apps/weather/weather_service.dart' show Place;
import 'ai_access.dart' show aiNewInstallKey;
import 'db/database.dart';
import 'settings.dart';

/// How far the first start came on this device: nothing for an install from before it existed, [_open] while it still
/// has to be finished, [_done] after. A device setting ("shell."), so no backup or other device ever changes it.
const firstStartKey = 'shell.firstStart';
const _open = 'open', _done = 'done';

/// The country a new install started in ("NL"), or "XX" when unknown. Only new installs have it: without it everything
/// that depends on it (news feeds, shops) stays as it always was. It comes along in a backup, so a new phone filled from
/// an older install behaves like that one.
const startCountryKey = 'start.country';

/// Whether [db] holds nothing of a person: no row anywhere, but the one calendar every install begins with.
///
/// Installs from before the first start always began with a city, spaces and cards, so one of those never counts as
/// empty, even if nothing was ever added to it.
Future<bool> isUntouched(AppDatabase db) async {
  // Rates, logs and what was deleted are Ember's own.
  const own = {'settings', 'fx_rates', 'sync_runs', 'deleted_items'};
  for (final t in db.allTables) {
    final name = t.actualTableName;
    if (own.contains(name)) continue;
    final rows = await db.customSelect('SELECT 1 FROM "$name" LIMIT ?', variables: [Variable.withInt(2)]).get();
    if (rows.length > (name == 'calendars' ? 1 : 0)) return false;
  }
  return true;
}

/// Whether to open on the first start instead of Home. Only for an install that is certainly new: in doubt, or when
/// anything goes wrong, the answer is no, because nobody who already uses Ember may ever land there.
Future<bool> needsFirstStart(AppDatabase db, AppSettings s) async {
  try {
    final state = s.raw(firstStartKey);
    if (state == _done || s.syncMode != 'off') return false;
    // Every install that was opened once before has settings: the first launch always wrote some. The mark of a new
    // database is there from its first moment, and only there.
    if (state == null && (await db.readSettings()).keys.any((k) => k != aiNewInstallKey)) return false;
    if (!await isUntouched(db)) {
      if (state == _open) await s.setRaw(firstStartKey, _done, quiet: true);
      return false;
    }
    if (state == null) await s.setRaw(firstStartKey, _open, quiet: true);
    return true;
  } catch (_) {
    return false;
  }
}

/// Someone's data came in during the first start (a backup, or their computer): Ember then opens as it was for them,
/// with nothing chosen on top.
Future<void> endFirstStartWithOwnData(AppSettings s) => s.setRaw(firstStartKey, _done, quiet: true);

/// Whether this install began with the first start, so permissions are asked when something needs them.
bool startedNew(AppSettings s) => s.raw(firstStartKey) != null;

/// Whether an install from before the first start still has to ask for notifications as Ember opens. It does so once; a
/// new install never does (see [hasReminderToCome]).
bool asksAsItOpens(AppSettings s) => !startedNew(s) && s.raw('asked-notifications') == null;

/// Asked before for notifications on this device. "device." keeps it out of backups: a new phone has to ask again.
const askedToNotifyKey = 'device.askedToNotify';

/// Whether anything is set that should ring or show later: a task or an event with a reminder still to come, or a
/// synced or restored one. Then, and not before, a new install asks to show notifications.
Future<bool> hasReminderToCome(AppDatabase db, DateTime now) async {
  final at = [Variable.withDateTime(now)];
  final rows = await db
      .customSelect(
        'SELECT 1 FROM todos WHERE done = 0 AND remind_at > ?1 UNION ALL '
        "SELECT 1 FROM events WHERE remind_minutes IS NOT NULL AND (start > ?1 OR repeat != 'none') LIMIT 1",
        variables: at,
      )
      .get();
  return rows.isNotEmpty;
}

/// What someone wants to use Ember for. Picks what sits on the bar and in the menu; everything else stays under Apps.
enum StartUse {
  days('Plan my days', 'Calendar and tasks', ['calendar', 'todo']),
  money('Follow my money', 'Spending, bills, savings', ['wallet']),
  lists('Keep lists and notes', 'To-do, notes, shopping', ['todo']),
  habits('Build habits', 'A tick a day', ['app:habits']),
  study('Study', 'Exams, lectures, deadlines', ['app:uni', 'calendar']),
  work('Work', 'Shifts, hours, days off', ['app:job', 'calendar']),
  research('Do research', 'Plan, tests, papers', ['research']),
  world('Weather and news', 'The forecast and headlines', ['app:weather', 'app:news']),
  mail('Read my mail', 'Gmail, Outlook and others', ['app:mail']);

  const StartUse(this.title, this.subtitle, this.pages);
  final String title;
  final String subtitle;

  /// What it puts on the bar, the most useful first, by the ids the bar and the menu use.
  final List<String> pages;
}

/// The bar after Ember: three pages for [uses], then Apps & Spaces, which holds the rest.
List<String> barFor(Set<StartUse> uses) {
  if (uses.isEmpty) return const ['calendar', 'todo', 'wallet', 'apps'];
  // First one page for every choice, then the second pages, so each choice gets its place.
  final pages = <String>{
    for (final n in [0, 1])
      for (final u in StartUse.values)
        if (uses.contains(u) && n < u.pages.length) u.pages[n],
  };
  return [...pages.take(3), 'apps'];
}

/// The side menu: everything picked, or the usual pages when nothing was.
List<String> menuFor(Set<StartUse> uses) => [
  ...{
    ...barFor(uses).where((id) => id != 'apps'),
    for (final u in StartUse.values)
      if (uses.contains(u)) ...u.pages,
    if (uses.isEmpty) ...['app:weather', 'app:clock'],
  },
  'apps',
];

/// What was chosen in the first start. Anything skipped is left out and gets a neutral value.
class StartChoices {
  String name = '';
  Set<StartUse> uses = {};
  String? currency;
  TempUnit? unit;
  Place? place;

  /// Null when that page was skipped: AI help then stays as Settings has it.
  bool? ai;
}

/// Saves [c] and marks the first start as finished. [region] fills in what was skipped.
Future<void> finishFirstStart(AppDatabase db, AppSettings s, StartChoices c, Region region) async {
  final country = c.place?.country ?? region.country ?? 'XX';
  await s.setRaw(startCountryKey, country, quiet: true);
  if (c.name.trim().isNotEmpty) await s.setName(c.name);
  await s.setCurrency(c.currency ?? region.currency);
  await s.setTempUnit(c.unit ?? region.unit);
  if (c.place case final p?) {
    await db.addCity(p.name, p.region, p.latitude, p.longitude);
    // Only the Dutch shops ask for a town.
    if (country == 'NL') await s.setRaw('shopping.city', p.name, quiet: true);
  }
  await db.addReadySpaces(job: c.uses.contains(StartUse.work), university: c.uses.contains(StartUse.study));
  await s.setRaw('shell.tabs', barFor(c.uses).join(','));
  await s.setRaw('shell.menu', menuFor(c.uses).join(','));
  if (c.ai case final on?) {
    await s.setRaw(aiEnabledKey, on ? 'on' : 'off');
    // What the AI may read stays closed here: its first question asks for that (aiAccessToAsk).
  }
  await s.setRaw(firstStartKey, _done, quiet: true);
}

/// Where the device seems to be, read from its time zone and language settings. No permission and no network.
class Region {
  const Region({this.country, this.city});

  /// [zone] as in "Europe/Amsterdam", [locale] the country of the device's language ("US").
  ///
  /// The time zone goes first: many people have their phone in American English without living there.
  factory Region.of({String? zone, String? locale}) {
    final parts = (zone ?? '').split('/');
    // "Etc/GMT-1" and "UTC" name no town.
    final city = parts.length > 1 && parts.first != 'Etc' ? parts.last.replaceAll('_', ' ') : null;
    final known = _zoneCountry[zone];
    final spoken = locale != null && RegExp(r'^[A-Z]{2}$').hasMatch(locale) ? locale : null;
    return Region(country: known ?? spoken, city: city);
  }

  /// Two letters, or null when unknown.
  final String? country;

  /// The town that names the time zone: a first guess for the weather, to be changed by hand.
  final String? city;

  String get currency => _currencyOf[country] ?? 'EUR';
  TempUnit get unit => _fahrenheit.contains(country) ? TempUnit.fahrenheit : TempUnit.celsius;

  /// The one of [found] in this country, else the first when the country is not known.
  Place? pick(List<Place> found) {
    if (country == null) return found.firstOrNull;
    return found.where((p) => p.country == country).firstOrNull;
  }
}

/// The currencies offered, the most used first. Convert has rates for all of them.
const startCurrencies = [
  ...['EUR', 'USD', 'GBP', 'CHF', 'SEK', 'NOK', 'DKK', 'PLN', 'CZK', 'HUF', 'RON', 'TRY', 'CAD', 'AUD', 'NZD'],
  ...['JPY', 'CNY', 'INR', 'KRW', 'SGD', 'HKD', 'BRL', 'MXN', 'ZAR', 'ILS', 'THB', 'IDR', 'MYR', 'PHP', 'ISK'],
];

const _fahrenheit = {'US', 'BS', 'BZ', 'KY', 'LR', 'PW', 'FM', 'MH'};

/// Countries with another currency than the euro, for the ones in [startCurrencies].
const _currencyOf = {
  ...{'US': 'USD', 'GB': 'GBP', 'CH': 'CHF', 'LI': 'CHF', 'SE': 'SEK', 'NO': 'NOK', 'DK': 'DKK', 'PL': 'PLN'},
  ...{'CZ': 'CZK', 'HU': 'HUF', 'RO': 'RON', 'TR': 'TRY', 'CA': 'CAD', 'AU': 'AUD', 'NZ': 'NZD', 'JP': 'JPY'},
  ...{'CN': 'CNY', 'IN': 'INR', 'KR': 'KRW', 'SG': 'SGD', 'HK': 'HKD', 'BR': 'BRL', 'MX': 'MXN', 'ZA': 'ZAR'},
  ...{'IL': 'ILS', 'TH': 'THB', 'ID': 'IDR', 'MY': 'MYR', 'PH': 'PHP', 'IS': 'ISK', 'PR': 'USD', 'EC': 'USD'},
};

const _zoneCountry = {
  ...{'Europe/Amsterdam': 'NL', 'Europe/Brussels': 'BE', 'Europe/Luxembourg': 'LU', 'Europe/Berlin': 'DE'},
  ...{'Europe/Vienna': 'AT', 'Europe/Zurich': 'CH', 'Europe/Paris': 'FR', 'Europe/Madrid': 'ES', 'Europe/Rome': 'IT'},
  ...{'Europe/Lisbon': 'PT', 'Europe/Athens': 'GR', 'Europe/London': 'GB', 'Europe/Dublin': 'IE'},
  ...{'Europe/Copenhagen': 'DK', 'Europe/Oslo': 'NO', 'Europe/Stockholm': 'SE', 'Europe/Helsinki': 'FI'},
  ...{'Europe/Tallinn': 'EE', 'Europe/Riga': 'LV', 'Europe/Vilnius': 'LT', 'Europe/Warsaw': 'PL'},
  ...{'Europe/Prague': 'CZ', 'Europe/Bratislava': 'SK', 'Europe/Budapest': 'HU', 'Europe/Bucharest': 'RO'},
  ...{'Europe/Sofia': 'BG', 'Europe/Zagreb': 'HR', 'Europe/Ljubljana': 'SI', 'Europe/Istanbul': 'TR'},
  ...{'Europe/Malta': 'MT', 'Asia/Nicosia': 'CY', 'Atlantic/Reykjavik': 'IS', 'Atlantic/Canary': 'ES'},
  ...{'America/New_York': 'US', 'America/Chicago': 'US', 'America/Denver': 'US', 'America/Phoenix': 'US'},
  ...{'America/Los_Angeles': 'US', 'America/Detroit': 'US', 'America/Anchorage': 'US', 'Pacific/Honolulu': 'US'},
  ...{'America/Toronto': 'CA', 'America/Vancouver': 'CA', 'America/Edmonton': 'CA', 'America/Winnipeg': 'CA'},
  ...{'America/Halifax': 'CA', 'America/Mexico_City': 'MX', 'America/Sao_Paulo': 'BR'},
  ...{'Australia/Sydney': 'AU', 'Australia/Melbourne': 'AU', 'Australia/Brisbane': 'AU', 'Australia/Perth': 'AU'},
  ...{'Australia/Adelaide': 'AU', 'Pacific/Auckland': 'NZ', 'Asia/Tokyo': 'JP', 'Asia/Seoul': 'KR'},
  ...{'Asia/Shanghai': 'CN', 'Asia/Hong_Kong': 'HK', 'Asia/Singapore': 'SG', 'Asia/Kolkata': 'IN'},
  ...{'Asia/Calcutta': 'IN', 'Asia/Bangkok': 'TH', 'Asia/Jakarta': 'ID', 'Asia/Kuala_Lumpur': 'MY'},
  ...{'Asia/Manila': 'PH', 'Asia/Jerusalem': 'IL', 'Africa/Johannesburg': 'ZA'},
};
