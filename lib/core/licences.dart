import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _interLicence = 'assets/fonts/LICENSE-Inter.txt';

/// Puts the licence of the Inter font on Settings → About → Open source licences. Flutter collects those of the
/// packages itself, but not of files kept in assets, and Inter's licence asks to come along with it.
void addFontLicences() => LicenseRegistry.addLicense(() async* {
  yield LicenseEntryWithLineBreaks(const ['Inter'], (await rootBundle.loadString(_interLicence)).replaceAll('\r', ''));
});
