# Building

## Toolchain

- Flutter 3.47 (the version CI uses is in `.github/workflows/build.yml`).
- Android: Android SDK and Java 17.
- Windows: Visual Studio with "Desktop development with C++".

```sh
flutter pub get
dart run build_runner build -d     # regenerate database.g.dart after editing database.dart
flutter analyze
flutter test
```

## Running

```sh
flutter run -d windows
flutter run -d <android device id>
```

## Screenshots

`screenshots/screenshots_test.dart` fills an in-memory database with demo data and renders the main screens
on a phone and a desktop size, light and dark, into `screenshots/out/`:

```sh
flutter test screenshots --update-goldens
```

The demo data is made up; no real account or payment appears in the screenshots.

## Continuous integration

`.github/workflows/build.yml` runs on every push to `main`:

1. `flutter analyze` and `flutter test`.
2. Android APK (arm64), a Windows zip and an unsigned iPhone `Ember.ipa` (built on macOS).
3. All three are attached to a single release tagged `latest`. If only the iPhone build fails, the release
   still goes out with the other two.
4. `Ember-play-bundle`: Ember as a signed `.aab` for Google Play, without the parts named in `WITHOUT` (see Editions). It is kept with the run (Actions → the run →
   Artifacts), not in the release, and nothing uploads it. `tool/check_bundle.py` checks it first: target API level,
   permissions, 16 KB memory pages, version code.

The iPhone build is deliberately unsigned (`--no-codesign`), so it needs no Apple developer account.
Sideloadly or AltStore signs it with a free Apple ID at install time; such a signature lasts 7 days.

`.github/workflows/keep-key.yml` runs twice a week so the cached Android signing key is not evicted.

## Editions

Two parts can be left out of a build. They are then not in the app at all: no pages, no code, no Android permissions.

| Switch | Leaves out |
| --- | --- |
| `--dart-define=BANK_LINKS=false` | Linking banks and Trading 212. Data another Ember fetched still comes in, is shown and syncs on |
| `--dart-define=AIRPODS=false` | The AirPods page, its Bluetooth permissions, background service and Android code |

The Dart side is `lib/core/build_switches.dart`; `android/app/build.gradle.kts` reads the same switches. Only the bundle for
Google Play uses them. To put one back in, take its word out of `WITHOUT` in the `bundle` job of `build.yml`. Their tests:
`flutter test test_play --dart-define=AIRPODS=false --dart-define=BANK_LINKS=false`.

## Versions

`1.4.2 (build 345)`:

- **1.4.2** is set by hand, in `pubspec.yaml` and `lib/core/app_info.dart` (a test keeps them the same). The last number
  goes up for a release with only fixes, the middle one when something new came in, the first one when Ember changes so
  much that people have to get used to it again.
- **345** is the number of the CI run and always goes up by itself.
- Android compares neither of those but the version code: 2000 + the build number, both for `Ember.apk` and for the
  bundle. It must never go down, so do not rename or recreate `build.yml`: its run number would start at 1 again.

## Signing Android builds

An installed Android app only accepts updates signed with the same key.

- **Default:** CI signs with a debug key kept in the Actions cache, so every build installs over the last.
- **Recommended for long-term use:** create your own release key and add it as repository secrets:

  | Secret | Value |
  | --- | --- |
  | `ANDROID_KEYSTORE_BASE64` | The `.jks` file, base64-encoded |
  | `ANDROID_KEYSTORE_PASSWORD` | Keystore password |
  | `ANDROID_KEY_ALIAS` | Key alias |
  | `ANDROID_KEY_PASSWORD` | Key password |

  When `ANDROID_KEYSTORE_BASE64` is set, CI signs with it instead. Never commit the keystore or its passwords.
  Switching keys means uninstalling once (export your data or use sync first).
