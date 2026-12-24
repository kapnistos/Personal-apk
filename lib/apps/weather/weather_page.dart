import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/format.dart';
import '../../core/load_banner.dart';
import '../../core/motion.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'rain_chart.dart';
import 'weather_service.dart';
import 'weather_summary.dart';

import 'package:hub/core/snack.dart';

/// Wind speed in km/h, or mph for people who read temperatures in Fahrenheit.
String formatSpeed(double kmh, TempUnit unit, {bool withUnit = true}) {
  final metric = unit == TempUnit.celsius;
  final v = (metric ? kmh : kmh / 1.609344).round();
  return withUnit ? '$v ${metric ? 'km/h' : 'mph'}' : '$v';
}

String formatTemp(double celsius, TempUnit unit, {bool withUnit = false}) {
  final v = unit == TempUnit.celsius ? celsius : celsius * 9 / 5 + 32;
  final s = '${v.round()}°';
  return withUnit ? '$s${unit == TempUnit.celsius ? 'C' : 'F'}' : s;
}

/// Runs [refreshSeen] every [every] while the page is really on screen, and once when it comes back. On a tab that
/// is not open, under another page, or with Ember in the background, nothing runs: the app can stay alive there
/// for hours and would load the weather for nobody.
mixin _WhileSeen<T extends StatefulWidget> on State<T>, WidgetsBindingObserver {
  Timer? _timer;
  bool _shown = false;
  bool _inFront = true;

  Duration get every => const Duration(minutes: 5);
  void refreshSeen();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shown = TickerMode.valuesOf(context).enabled;
    if (shown == _shown) return;
    _shown = shown;
    _update();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Inactive is still visible: a call on top, or another window in use on the computer.
    final inFront = state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;
    if (inFront == _inFront) return;
    _inFront = inFront;
    _update();
  }

  void _update() {
    final first = _timer == null;
    _timer?.cancel();
    if (!_shown || !_inFront) return;
    _timer = Timer.periodic(every, (_) => refreshSeen());
    if (!first) refreshSeen();
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

class WeatherPage extends StatefulWidget {
  const WeatherPage({super.key});

  @override
  State<WeatherPage> createState() => _WeatherPageState();
}

class _WeatherPageState extends State<WeatherPage> {
  // Kept so a redraw doesn't start a new database query.
  late final _cities = context.db.watchCities();

  void _select(int id) => context.settings.setRaw('weather.city', '$id');

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<City>>(
      stream: _cities,
      builder: (context, snap) {
        final cities = snap.data ?? const <City>[];
        final city = selectedCity(context, cities);
        return Scaffold(
          appBar: HubBar(
            title: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => showLocationPicker(context),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.place_outlined, size: 20),
                    const SizedBox(width: 6),
                    Flexible(child: Text(city?.name ?? 'Weather', overflow: TextOverflow.ellipsis)),
                    const Icon(Icons.arrow_drop_down_rounded),
                  ],
                ),
              ),
            ),
            actions: [
              IconButton(
                tooltip: 'Use my location',
                icon: const Icon(Icons.my_location_rounded),
                onPressed: () => useMyLocation(context),
              ),
              IconButton(
                tooltip: 'Manage cities',
                icon: const Icon(Icons.tune_rounded),
                onPressed: () => showCityManager(context),
              ),
              const SizedBox(width: 4),
            ],
          ),
          body: !snap.hasData
              ? const SizedBox.shrink()
              : cities.isEmpty
              ? EmptyState(
                  icon: Icons.location_city_rounded,
                  title: 'No cities yet',
                  message: 'Add a city to see its forecast',
                  action: FilledButton.icon(
                    onPressed: () => showCityManager(context),
                    icon: const Icon(Icons.add_rounded),
                    label: const Text('Add city'),
                  ),
                )
              : Column(
                  children: [
                    if (cities.length > 1)
                      SizedBox(
                        height: 48,
                        child: ListView.separated(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          scrollDirection: Axis.horizontal,
                          itemCount: cities.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 8),
                          itemBuilder: (context, i) {
                            final c = cities[i];
                            return Center(
                              child: ChoiceChip(
                                label: Text(c.name),
                                selected: c.id == city!.id,
                                showCheckmark: false,
                                onSelected: (_) => _select(c.id),
                              ),
                            );
                          },
                        ),
                      ),
                    Expanded(
                      // "My location" keeps its id when it moves, so the place is part of the key.
                      child: _CityForecast(key: ValueKey((city!.id, city.latitude, city.longitude)), city: city),
                    ),
                  ],
                ),
        );
      },
    );
  }
}

class _CityForecast extends StatefulWidget {
  const _CityForecast({super.key, required this.city});
  final City city;

  @override
  State<_CityForecast> createState() => _CityForecastState();
}

class _CityForecastState extends State<_CityForecast> with WidgetsBindingObserver, _WhileSeen {
  Forecast? _forecast;
  Object? _error;

  /// What the rain card shows, so the outlook above it says the same.
  Nowcast? _rain;

  @override
  void initState() {
    super.initState();
    final lat = widget.city.latitude, lon = widget.city.longitude;
    // An older forecast stays on screen while a fresh one loads, and if loading fails.
    final fresh = WeatherService.instance.cached(lat, lon);
    _forecast = fresh ?? WeatherService.instance.lastKnown(lat, lon);
    if (fresh == null) _load();
    WeatherService.instance.sourceChanges.addListener(refreshSeen);
  }

  @override
  void dispose() {
    WeatherService.instance.sourceChanges.removeListener(refreshSeen);
    super.dispose();
  }

  /// Cheap while the forecast is fresh; the redraw also moves the hours along.
  @override
  void refreshSeen() => _load();

  final _nowcastKey = GlobalKey<RainNowcastCardState>();

  Future<void> _load({bool force = false}) async {
    if (force) _nowcastKey.currentState?.reload();
    if (_forecast == null) {
      // What was loaded before Ember was last closed, while the new one is on its way.
      await WeatherService.instance.restore();
      final old = WeatherService.instance.lastKnown(widget.city.latitude, widget.city.longitude);
      if (!mounted) return;
      if (old != null) setState(() => _forecast = old);
    }
    try {
      final f = await WeatherService.instance.forecast(widget.city.latitude, widget.city.longitude, force: force);
      if (mounted) {
        setState(() {
          _forecast = f;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  void _retry() {
    setState(() => _error = null);
    _load(force: true);
  }

  @override
  Widget build(BuildContext context) {
    final f = _forecast;
    final error = _error;
    if (f == null) {
      if (error != null) return LoadFailedState(what: 'the forecast', error: error, onRetry: _retry);
      return const SingleChildScrollView(child: Skeleton(lines: 6, padding: EdgeInsets.fromLTRB(16, 12, 16, 12)));
    }
    final unit = context.settings.tempUnit;
    final outlook = buildDayOutlook(f.hours, f.localNow, rain: _rain);
    return RefreshIndicator(
      onRefresh: () => _load(force: true),
      child: ListView(
        primary: true,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (error != null)
            StaleBanner(
              what: 'the weather',
              error: error,
              loadedAt: f.fetchedAt,
              onRetry: _retry,
              padding: const EdgeInsets.only(bottom: 12),
            ),
          ContentWidth(
            child: _NowCard(city: widget.city, f: f, unit: unit),
          ),
          if (outlook != null) ...[const SizedBox(height: 12), ContentWidth(child: _OutlookCard(text: outlook))],
          const SizedBox(height: 16),
          ContentWidth(
            child: RainNowcastCard(
              key: _nowcastKey,
              city: widget.city,
              onLoaded: (n) {
                if (mounted && n != _rain) setState(() => _rain = n);
              },
            ),
          ),
          const SizedBox(height: 16),
          ContentWidth(
            child: _HourlyStrip(f: f, unit: unit),
          ),
          const SizedBox(height: 16),
          ContentWidth(
            child: _DailyList(f: f, unit: unit),
          ),
          const SizedBox(height: 16),
          ContentWidth(
            child: _Details(f: f, unit: unit),
          ),
          const SizedBox(height: 16),
          const ContentWidth(child: WeatherSourcesCard()),
          const SizedBox(height: 12),
          ContentWidth(
            child: Text(
              ['Updated ${loadedWhen(f.fetchedAt)} · ${f.source}', ?f.note].join('\n'),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Palette.of(context).muted),
            ),
          ),
        ],
      ),
    );
  }
}

class _NowCard extends StatelessWidget {
  const _NowCard({required this.city, required this.f, required this.unit});
  final City city;
  final Forecast f;
  final TempUnit unit;

  @override
  Widget build(BuildContext context) {
    final today = f.daysFrom().firstOrNull;
    // Right after a start this can be yesterday's forecast, until the new one is in. What it said about this hour is
    // closer than what was measured then, and it says how old it is.
    final hour = f.old ? f.hoursFrom().firstOrNull : null;
    final temperature = hour?.temperature ?? f.temperature, code = hour?.code ?? f.code;
    final isDay = hour?.isDay ?? f.isDay;
    const white = Colors.white;
    final dim = Colors.white.withValues(alpha: 0.78);
    return Container(
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 22),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: WeatherCode.gradient(code, isDay),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(city.name, style: Theme.of(context).textTheme.titleLarge?.copyWith(color: white)),
          if (city.region.isNotEmpty) Text(city.region, style: TextStyle(color: dim)),
          if (f.utcOffset != null && f.utcOffset != DateTime.now().timeZoneOffset)
            _LocalTime(
              offset: f.utcOffset!,
              style: TextStyle(color: dim),
            ),
          const SizedBox(height: 18),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              // With the largest text sizes the number shrinks to fit beside the icon instead of running off.
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.bottomLeft,
                  child: Text(
                    formatTemp(temperature, unit),
                    style: const TextStyle(
                      fontFamily: display,
                      fontSize: 84,
                      height: 0.95,
                      fontWeight: FontWeight.w400,
                      color: white,
                      letterSpacing: -3,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Icon(WeatherCode.icon(code, isDay: isDay), size: 56, color: white),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            WeatherCode.label(code),
            style: const TextStyle(color: white, fontSize: 17, fontWeight: FontWeight.w600),
          ),
          if (today != null)
            Text(
              'High ${formatTemp(today.max, unit)} · Low ${formatTemp(today.min, unit)}'
              '${f.old ? '' : ' · Feels like ${formatTemp(f.feelsLike, unit)}'}',
              style: TextStyle(color: dim),
            ),
          if (f.old) Text('From the forecast loaded ${loadedWhen(f.fetchedAt)}', style: TextStyle(color: dim)),
        ],
      ),
    );
  }
}

/// "It is 03:20 there", with the weekday when the place is on another day.
class _LocalTime extends StatefulWidget {
  const _LocalTime({required this.offset, required this.style});
  final Duration offset;
  final TextStyle style;

  @override
  State<_LocalTime> createState() => _LocalTimeState();
}

class _LocalTimeState extends State<_LocalTime> with WidgetsBindingObserver, _WhileSeen {
  @override
  Duration get every => const Duration(seconds: 15);
  @override
  void refreshSeen() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final there = placeNow(widget.offset);
    final sameDay = dateOnly(there) == dateOnly(DateTime.now());
    return Text(
      'It is ${DateFormat.Hm().format(there)}${sameDay ? '' : ' on ${DateFormat.EEEE().format(there)}'} there',
      style: widget.style,
    );
  }
}

class _OutlookCard extends StatelessWidget {
  const _OutlookCard({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.line),
      ),
      child: Row(
        children: [
          Icon(Icons.schedule_rounded, size: 18, color: p.muted),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "Today's outlook",
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.muted),
                ),
                const SizedBox(height: 2),
                Text(
                  text,
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: p.ink),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HourlyStrip extends StatelessWidget {
  const _HourlyStrip({required this.f, required this.unit});
  final Forecast f;
  final TempUnit unit;

  @override
  Widget build(BuildContext context) {
    final hours = f.hoursFrom().take(24).toList();
    if (hours.isEmpty) return const SizedBox.shrink();
    return GroupSection(
      title: 'Next 24 hours',
      child: _Hours(f: f, unit: unit, hours: hours, startsNow: true),
    );
  }
}

/// Hours side by side: time, sky, chance of rain and temperature.
class _Hours extends StatelessWidget {
  const _Hours({required this.f, required this.unit, required this.hours, this.startsNow = false});
  final Forecast f;
  final TempUnit unit;
  final List<HourForecast> hours;
  final bool startsNow;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    // Grows with the text, so large letters are not cut off.
    final scale = math.max(1.0, MediaQuery.textScalerOf(context).scale(14) / 14);
    return SizedBox(
      height: 46 + 62 * scale,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        itemCount: hours.length,
        separatorBuilder: (_, _) => const SizedBox(width: 4),
        itemBuilder: (context, i) {
          final h = hours[i];
          final day = f.days.where((d) => dateOnly(d.date) == dateOnly(h.time)).firstOrNull;
          final now = startsNow && i == 0;
          // While the forecast is new its first hour shows what it is like right now, not the hour's average.
          final measured = now && !f.old && identical(h, f.hours.first);
          final isDay = measured
              ? f.isDay
              : h.isDay ?? (day == null || (h.time.isAfter(day.sunrise) && h.time.isBefore(day.sunset)));
          final code = measured ? f.code : h.code;
          final temp = formatTemp(measured ? f.temperature : h.temperature, unit);
          return Semantics(
            label: [
              now ? 'Now' : DateFormat.Hm().format(h.time),
              WeatherCode.label(code),
              temp,
              if (h.rainChance >= 20) '${h.rainChance}% chance of rain',
            ].join(', '),
            excludeSemantics: true,
            child: SizedBox(
              width: 24 + 32 * scale,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    now ? 'Now' : DateFormat.H().format(h.time),
                    maxLines: 1,
                    style: TextStyle(color: p.muted, fontSize: 13, fontWeight: FontWeight.w500),
                  ),
                  const SizedBox(height: 8),
                  Icon(WeatherCode.icon(code, isDay: isDay), size: 22, color: p.ink),
                  SizedBox(
                    height: 16 * scale,
                    child: h.rainChance >= 20
                        ? Text(
                            '${h.rainChance}%',
                            maxLines: 1,
                            style: const TextStyle(
                              fontSize: 12,
                              color: TileColors.weather,
                              fontWeight: FontWeight.w600,
                            ),
                          )
                        : null,
                  ),
                  Text(temp, maxLines: 1, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _DailyList extends StatelessWidget {
  const _DailyList({required this.f, required this.unit});
  final Forecast f;
  final TempUnit unit;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final now = f.localNow;
    final days = f.daysFrom(now);
    if (days.isEmpty) return const SizedBox.shrink();
    final lo = days.map((d) => d.min).reduce(math.min);
    final hi = days.map((d) => d.max).reduce(math.max);
    final span = math.max(1.0, hi - lo);
    final scale = math.max(1.0, MediaQuery.textScalerOf(context).scale(14) / 14);
    final large = scale > 1.2;
    return GroupSection(
      title: days.length == 1 ? 'Today' : '${days.length}-day forecast',
      child: Column(
        children: [
          for (final d in days)
            _row(
              context,
              d,
              now,
              Builder(
                builder: (context) {
                  // Today where the forecast is for, which can be tomorrow here.
                  final name = Text(
                    large ? _shortDay(d.date, now) : friendlyDay(d.date, now: now),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w500),
                  );
                  final icon = Icon(WeatherCode.icon(d.code), size: 20, color: p.ink);
                  final rain = SizedBox(
                    width: 40 * scale,
                    child: d.rainChance >= 20
                        ? Text(
                            ' ${d.rainChance}%',
                            maxLines: 1,
                            style: const TextStyle(
                              fontSize: 12,
                              color: TileColors.weather,
                              fontWeight: FontWeight.w600,
                            ),
                          )
                        : null,
                  );
                  final low = SizedBox(
                    width: 36 * scale,
                    child: Text(
                      formatTemp(d.min, unit),
                      maxLines: 1,
                      textAlign: TextAlign.right,
                      style: TextStyle(color: p.muted),
                    ),
                  );
                  final high = SizedBox(
                    width: 36 * scale,
                    child: Text(
                      formatTemp(d.max, unit),
                      maxLines: 1,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  );
                  // Large text needs the room of the bar, and the sky goes under the day.
                  if (large) {
                    return Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              name,
                              Row(
                                children: [
                                  icon,
                                  Flexible(child: rain),
                                ],
                              ),
                            ],
                          ),
                        ),
                        low,
                        const SizedBox(width: 10),
                        high,
                      ],
                    );
                  }
                  return Row(
                    children: [
                      SizedBox(width: 92 * scale, child: name),
                      icon,
                      rain,
                      low,
                      const SizedBox(width: 10),
                      Expanded(
                        child: _RangeBar(from: (d.min - lo) / span, to: (d.max - lo) / span),
                      ),
                      const SizedBox(width: 10),
                      high,
                    ],
                  );
                },
              ),
            ),
          const SizedBox(height: 6),
        ],
      ),
    );
  }

  static String _shortDay(DateTime d, DateTime now) =>
      dateOnly(d) == dateOnly(now) ? 'Today' : DateFormat('EEE').format(d);

  Widget _row(BuildContext context, DayForecast d, DateTime now, Widget content) {
    final hours = _hoursOf(f, d, now);
    return Semantics(
      button: hours.isNotEmpty,
      label: [
        friendlyDay(d.date, now: now),
        WeatherCode.label(d.code),
        'low ${formatTemp(d.min, unit)}',
        'high ${formatTemp(d.max, unit)}',
        if (d.rainChance >= 20) '${d.rainChance}% chance of rain',
      ].join(', '),
      onTap: hours.isEmpty ? null : () => _showDay(context, f, d, hours, unit, now),
      excludeSemantics: true,
      child: InkWell(
        onTap: hours.isEmpty ? null : () => _showDay(context, f, d, hours, unit, now),
        child: Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12), child: content),
      ),
    );
  }
}

/// The day's range from coldest to warmest within the whole forecast, as fractions.
class _RangeBar extends StatelessWidget {
  const _RangeBar({required this.from, required this.to});
  final double from;
  final double to;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return LayoutBuilder(
      builder: (context, c) {
        // At least a dot, also at the far right.
        final dot = math.min(6.0, c.maxWidth);
        final left = math.min(from * c.maxWidth, c.maxWidth - dot);
        return SizedBox(
          height: 6,
          child: Stack(
            children: [
              Container(
                decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(3)),
              ),
              Positioned(
                left: left,
                width: math.min(math.max(dot, (to - from) * c.maxWidth), c.maxWidth - left),
                top: 0,
                bottom: 0,
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(3),
                    gradient: const LinearGradient(colors: [Color(0xFF6FB1E8), Color(0xFFE9A23B)]),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// What is known hour by hour about [d], without the hours that are over.
List<HourForecast> _hoursOf(Forecast f, DayForecast d, DateTime now) => [
  for (final h in f.hoursFrom(now))
    if (dateOnly(h.time) == dateOnly(d.date)) h,
];

String _sunLine(DayForecast d) => d.sunUpAllDay
    ? 'Up all day'
    : d.sunDownAllDay
    ? 'Down all day'
    : '${DateFormat.Hm().format(d.sunrise)} · ${DateFormat.Hm().format(d.sunset)}';

/// One day hour by hour.
void _showDay(BuildContext context, Forecast f, DayForecast d, List<HourForecast> hours, TempUnit unit, DateTime now) {
  final wettest = hours.reduce((a, b) => b.rainChance > a.rainChance ? b : a);
  showSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) {
      final p = Palette.of(context);
      final muted = TextStyle(color: p.muted, fontSize: 14);
      return SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(friendlyDay(d.date, now: now), style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: 4),
                    Text(
                      '${WeatherCode.label(d.code)} · High ${formatTemp(d.max, unit)} · Low ${formatTemp(d.min, unit)}',
                      style: TextStyle(color: p.ink, fontSize: 15),
                    ),
                    const SizedBox(height: 2),
                    if (wettest.rainChance >= 20)
                      Text(
                        'Rain most likely around ${DateFormat.Hm().format(wettest.time)} (${wettest.rainChance}%)',
                        style: muted,
                      ),
                    Text('Sun: ${_sunLine(d)}', style: muted),
                  ],
                ),
              ),
              _Hours(f: f, unit: unit, hours: hours),
              const SizedBox(height: 20),
            ],
          ),
        ),
      );
    },
  );
}

class _Details extends StatelessWidget {
  const _Details({required this.f, required this.unit});
  final Forecast f;
  final TempUnit unit;

  @override
  Widget build(BuildContext context) {
    final today = f.daysFrom().firstOrNull;
    final dir = f.windDirection == null ? '' : ' ${compassPoint(f.windDirection!)}';
    final gusts = f.gusts;
    // Measured hours ago says nothing about now.
    final measured = !f.old;
    final items = [
      if (measured) (Icons.thermostat_rounded, 'Feels like', formatTemp(f.feelsLike, unit)),
      if (measured && f.humidity > 0) (Icons.water_drop_outlined, 'Humidity', '${f.humidity}%'),
      if (measured) (Icons.air_rounded, 'Wind', '${formatSpeed(f.wind, unit)}$dir'),
      if (measured && gusts != null) (Icons.storm_outlined, 'Gusts', formatSpeed(gusts, unit)),
      if (measured && f.uvIndex != null)
        (Icons.wb_sunny_outlined, 'UV index', '${f.uvIndex!.round()} · ${uvLabel(f.uvIndex!)}'),
      if (today != null) (Icons.wb_twilight_rounded, 'Sunrise and sunset', _sunLine(today)),
      if (today != null) (Icons.umbrella_outlined, 'Rain chance today', '${today.rainChance}%'),
      if (measured && f.pressure != null) (Icons.speed_rounded, 'Pressure', '${f.pressure!.round()} hPa'),
    ];
    final p = Palette.of(context);
    return LayoutBuilder(
      builder: (context, c) {
        final cols = c.maxWidth > 560 ? 3 : 2;
        final w = (c.maxWidth - (cols - 1) * 10) / cols;
        return Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (final (icon, label, value) in items)
              SizedBox(
                width: w,
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Icon(icon, size: 20, color: p.muted),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: p.muted, fontSize: 13),
                              ),
                              Text(
                                value,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

Future<void> showCityManager(BuildContext context) {
  return showSheet(
    context: context,
    isScrollControlled: true,
    builder: (_) => Hub(db: context.db, settings: context.settings, child: const _CityManager()),
  );
}

class _CityManager extends StatefulWidget {
  const _CityManager();

  @override
  State<_CityManager> createState() => _CityManagerState();
}

class _CityManagerState extends State<_CityManager> {
  // Kept so typing or the keyboard sliding in doesn't start a new database query.
  late final _cities = context.db.watchCities();
  final _controller = TextEditingController();
  Timer? _debounce;
  List<Place> _results = [];
  bool _searching = false;
  String? _error;

  /// The city just removed, offered back for a few seconds. Shown inside the sheet, because a snackbar would sit
  /// behind it.
  City? _removed;
  Timer? _removedTimer;

  @override
  void dispose() {
    _debounce?.cancel();
    _removedTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _remove(City c) async {
    await context.db.deleteCity(c.id);
    _removedTimer?.cancel();
    _removedTimer = Timer(const Duration(seconds: 6), () {
      if (mounted) setState(() => _removed = null);
    });
    if (mounted) setState(() => _removed = c);
  }

  Future<void> _undoRemove() async {
    final c = _removed;
    if (c == null) return;
    _removedTimer?.cancel();
    setState(() => _removed = null);
    await context.db.restoreCity(c);
  }

  void _onChanged(String text) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () => _search(text));
  }

  Future<void> _search(String text) async {
    if (text.trim().length < 2) {
      setState(() {
        _results = [];
        _error = null;
      });
      return;
    }
    setState(() => _searching = true);
    try {
      final r = await WeatherService.instance.search(text);
      if (mounted && _controller.text == text) {
        setState(() {
          _results = r;
          _error = null;
        });
      }
    } catch (e) {
      // An answer to older text says nothing about what is typed now.
      if (mounted && _controller.text == text) {
        setState(
          () => _error = e is WeatherException ? e.message : 'Search is not working right now. Try again in a moment.',
        );
      }
    } finally {
      if (mounted && (_controller.text == text || _controller.text.trim().length < 2)) {
        setState(() => _searching = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final db = context.db;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Text('Cities', style: Theme.of(context).textTheme.titleLarge),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                controller: _controller,
                onChanged: _onChanged,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: 'Search for a city',
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _searching
                      ? const Padding(
                          padding: EdgeInsets.all(14),
                          child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                        )
                      : null,
                ),
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                child: Text(_error!, style: TextStyle(color: p.danger)),
              ),
            MakeRoom(
              child: _removed == null
                  ? const SizedBox(width: double.infinity)
                  : Padding(
                      padding: const EdgeInsets.fromLTRB(20, 10, 12, 0),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text('${_removed!.name} removed', style: TextStyle(color: p.muted)),
                          ),
                          TextButton(onPressed: _undoRemove, child: const Text('Undo')),
                        ],
                      ),
                    ),
            ),
            Flexible(
              child: _controller.text.trim().length >= 2
                  ? ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      children: [
                        for (final r in _results)
                          Press(
                            child: ListTile(
                              leading: const Icon(Icons.place_outlined),
                              title: Text(r.name),
                              subtitle: Text(r.region),
                              trailing: const Icon(Icons.add_rounded),
                              onTap: () async {
                                _debounce?.cancel();
                                await db.addCity(r.name, r.region, r.latitude, r.longitude);
                                // The sheet can be swiped away in the meantime.
                                if (!mounted) return;
                                _controller.clear();
                                setState(() => _results = []);
                              },
                            ),
                          ),
                        if (_results.isEmpty && !_searching && _error == null)
                          Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              'No matches',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: p.muted),
                            ),
                          ),
                      ],
                    )
                  : StreamBuilder<List<City>>(
                      stream: _cities,
                      builder: (context, snap) {
                        final cities = snap.data ?? const <City>[];
                        return ReorderableListView.builder(
                          shrinkWrap: true,
                          buildDefaultDragHandles: false,
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          itemCount: cities.length,
                          onReorderItem: (from, to) {
                            final list = [...cities];
                            list.insert(to, list.removeAt(from));
                            db.reorderCities(list);
                          },
                          itemBuilder: (context, i) {
                            final c = cities[i];
                            return ListTile(
                              key: ValueKey(c.id),
                              leading: ReorderableDragStartListener(
                                index: i,
                                child: const Icon(Icons.drag_indicator_rounded),
                              ),
                              title: Text(c.name),
                              subtitle: c.region.isEmpty ? null : Text(c.region),
                              trailing: IconButton(
                                tooltip: 'Remove',
                                icon: const Icon(Icons.close_rounded),
                                onPressed: () => _remove(c),
                              ),
                            );
                          },
                        );
                      },
                    ),
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }
}

/// Rain over the next few hours, minute by minute where radar data exists.
class RainNowcastCard extends StatefulWidget {
  const RainNowcastCard({super.key, required this.city, this.onLoaded});
  final City city;
  final ValueChanged<Nowcast>? onLoaded;

  @override
  State<RainNowcastCard> createState() => RainNowcastCardState();
}

class RainNowcastCardState extends State<RainNowcastCard> with WidgetsBindingObserver, _WhileSeen {
  Nowcast? _data;
  bool _failed = false;
  RainPoint? _touched;

  @override
  void initState() {
    super.initState();
    reload(force: false);
  }

  /// Radar moves on every five minutes; keep the chart starting at now while the page stays open.
  @override
  void refreshSeen() => reload(force: false);

  Future<void> reload({bool force = true}) async {
    try {
      final n = await WeatherService.instance.nowcast(widget.city.latitude, widget.city.longitude, force: force);
      if (mounted) {
        setState(() {
          _data = n;
          _failed = false;
        });
        widget.onLoaded?.call(n);
      }
    } on WeatherException {
      if (mounted) setState(() => _failed = true);
    }
  }

  static String _mm(double v) => v < 10 ? v.toStringAsFixed(1) : v.round().toString();

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final hm = DateFormat.Hm().format;
    final n = _data?.upcoming();
    if (n == null || n.points.isEmpty) {
      if (n == null && !_failed) {
        return const GroupSection(
          title: 'Rain, next hours',
          child: SizedBox(height: 190, child: Skeleton(lines: 2, leading: false)),
        );
      }
      return GroupSection(
        title: 'Rain, next hours',
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          // The button goes below when large text leaves no room beside it.
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                _failed ? 'Rain radar is not reachable right now.' : 'No short-term rain data for this place.',
                style: TextStyle(color: p.muted, fontSize: 14),
              ),
              TextButton(onPressed: () => reload(), child: const Text('Try again')),
            ],
          ),
        ),
      );
    }

    final touched = _touched;
    final peak = n.peak;
    final String detail;
    if (touched != null) {
      final level = RainLevel.of(touched.mmPerHour);
      detail = level == RainLevel.none
          ? '${hm(touched.time)}  ·  Dry'
          : '${hm(touched.time)}  ·  ${level.label}  ·  ${_mm(touched.mmPerHour)} mm/h';
    } else if (peak != null) {
      detail =
          'Heaviest around ${hm(peak.time)}, ${RainLevel.of(peak.mmPerHour).label.toLowerCase()} '
          '(${_mm(peak.mmPerHour)} mm/h)';
    } else {
      detail = 'Touch the chart to see any moment';
    }
    final radarUntil = n.radarUntil;
    final hasModel = radarUntil != null && radarUntil.isBefore(n.end);

    return GroupSection(
      title: 'Rain, next hours',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(n.summary(hm), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
            const SizedBox(height: 2),
            Text(
              detail,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: touched != null ? p.ink : p.muted,
                fontSize: 13.5,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 14),
            Semantics(
              label: '${n.summary(hm)}. $detail',
              child: RainChart(nowcast: n, onSelect: (pt) => setState(() => _touched = pt)),
            ),
            const SizedBox(height: 10),
            Text(
              radarUntil == null
                  ? 'Open-Meteo model, 15-minute steps'
                  : hasModel
                  ? 'Buienradar radar to ${hm(radarUntil)}, then Open-Meteo model'
                  : 'Buienradar radar, 5-minute steps',
              style: TextStyle(color: p.muted, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}

/// The city the person picked last, or the first one.
City? selectedCity(BuildContext context, List<City> cities) {
  final id = int.tryParse(context.settings.raw('weather.city') ?? '');
  return cities.where((c) => c.id == id).firstOrNull ?? cities.firstOrNull;
}

/// Adds (or moves) a "My location" city at the device position and selects it.
Future<void> useMyLocation(BuildContext context) async {
  final db = context.db;
  final settings = context.settings;
  final messenger = ScaffoldMessenger.of(context);
  try {
    if (!await Geolocator.isLocationServiceEnabled()) {
      messenger.showOnly(const SnackBar(persist: false, content: Text('Location is turned off on this device.')));
      return;
    }
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
    if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
      messenger.showOnly(const SnackBar(persist: false, content: Text('Ember needs location permission for this.')));
      return;
    }
    final pos = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(accuracy: LocationAccuracy.low, timeLimit: Duration(seconds: 20)),
    );
    final name = await WeatherService.instance.placeName(pos.latitude, pos.longitude) ?? 'My location';
    final cities = await db.watchCities().first;
    final existing = cities.where((c) => c.region == 'Current location').firstOrNull;
    if (existing != null) {
      await db.updateCity(existing.copyWith(name: name, latitude: pos.latitude, longitude: pos.longitude));
      await settings.setRaw('weather.city', '${existing.id}');
    } else {
      await db.addCity(name, 'Current location', pos.latitude, pos.longitude);
      final added = (await db.watchCities().first).where((c) => c.region == 'Current location').first;
      await settings.setRaw('weather.city', '${added.id}');
    }
  } catch (e) {
    messenger.showOnly(
      SnackBar(
        persist: false,
        content: Text(
          e is TimeoutException
              ? 'Finding your location took too long. Try again outside.'
              : 'Could not get your location.',
        ),
      ),
    );
  }
}

/// A sheet listing saved places, with "use my location" and "add a city".
void showLocationPicker(BuildContext context) {
  final db = context.db;
  final settings = context.settings;
  showSheet(
    context: context,
    showDragHandle: true,
    builder: (sheet) => Hub(
      db: db,
      settings: settings,
      child: StreamBuilder<List<City>>(
        stream: db.watchCities(),
        builder: (sheet, snap) {
          final cities = snap.data ?? const <City>[];
          final current = selectedCity(sheet, cities);
          return SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                Press(
                  child: ListTile(
                    leading: const Icon(Icons.my_location_rounded),
                    title: const Text('Use my location'),
                    onTap: () {
                      Navigator.pop(sheet);
                      useMyLocation(context);
                    },
                  ),
                ),
                const Divider(),
                for (final c in cities)
                  Press(
                    child: ListTile(
                      leading: Icon(
                        c.id == current?.id ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                        color: c.id == current?.id ? TileColors.weather : null,
                      ),
                      title: Text(c.name),
                      subtitle: c.region.isEmpty ? null : Text(c.region),
                      onTap: () {
                        settings.setRaw('weather.city', '${c.id}');
                        Navigator.pop(sheet);
                      },
                    ),
                  ),
                Press(
                  child: ListTile(
                    leading: const Icon(Icons.add_location_alt_outlined),
                    title: const Text('Add or remove cities'),
                    onTap: () {
                      Navigator.pop(sheet);
                      showCityManager(context);
                    },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    ),
  );
}

/// Says where each part of the forecast comes from, and lets you add the Google key.
class WeatherSourcesCard extends StatelessWidget {
  const WeatherSourcesCard({super.key});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final settings = context.settings;
    final hasGoogle = settings.googleWeatherKey.isNotEmpty;
    Widget row(IconData icon, String title, String body) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: TileColors.weather),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(body, style: TextStyle(color: p.muted, fontSize: 14, height: 1.35)),
              ],
            ),
          ),
        ],
      ),
    );
    return GroupSection(
      title: 'Where the forecast comes from',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            row(
              Icons.grain_rounded,
              'Next 4 hours: Buienradar',
              'Rain radar for the next 2 hours (Netherlands and Belgium), then 15-minute steps up to 4 hours.',
            ),
            row(
              Icons.calendar_view_week_rounded,
              hasGoogle ? 'Hours and days ahead: Google Weather' : 'Hours and days ahead: Open-Meteo',
              hasGoogle
                  ? 'Google Weather API with your own key. If Google fails, Ember falls back to Open-Meteo.'
                  : 'Free and good. Add a Google Weather API key to use Google\'s forecast instead.',
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => editGoogleWeatherKey(context),
                icon: const Icon(Icons.key_rounded, size: 18),
                label: Text(hasGoogle ? 'Change Google key' : 'Add Google key'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> editGoogleWeatherKey(BuildContext context) async {
  final settings = context.settings;
  final c = TextEditingController(text: settings.googleWeatherKey);
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Google Weather API key'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'In Google Cloud Console: create a project, enable "Weather API", then '
            'APIs & Services → Credentials → Create API key. Google gives a free monthly allowance.',
            style: TextStyle(height: 1.4),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: c,
            decoration: const InputDecoration(labelText: 'API key'),
          ),
        ],
      ),
      actions: [
        if (settings.googleWeatherKey.isNotEmpty)
          TextButton(
            onPressed: () {
              c.text = '';
              Navigator.pop(context, true);
            },
            child: const Text('Remove'),
          ),
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Save')),
      ],
    ),
  );
  if (ok == true) {
    await settings.setGoogleWeatherKey(c.text);
    WeatherService.instance.clearCache();
  }
}
