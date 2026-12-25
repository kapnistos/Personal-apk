/// What an Ember is built with. No Flutter and no imports: everything may use this.
library;

/// Whether this Ember can link banks and Trading 212 itself. Off (`--dart-define=BANK_LINKS=false`) their pages, keys and
/// fetching are not in the app at all, not just hidden; what another Ember fetched still comes in by sync or a backup,
/// is shown and goes on to other devices. CI builds the bundle for Google Play that way.
const hasBankLinks = bool.fromEnvironment('BANK_LINKS', defaultValue: true);

/// The same for the AirPods controls (`--dart-define=AIRPODS=false`), with their Android side: android/app/build.gradle.kts
/// reads this very switch.
///
/// Both must stay `const` and be asked for with a plain `if` or `?:`, on their own: with `if (hasBankLinks && other)` the
/// compiler keeps the code. tool/check_bundle.py
/// looks for what may not be left.
const hasAirPods = bool.fromEnvironment('AIRPODS', defaultValue: true);
