/// The mailbox as the rest of Ember may use it: look, search, open, and send what the person wrote and sent.
///
/// What moves, deletes or marks emails (`MailBox`) is left out on purpose. Only the pages in this folder, where the
/// person taps, import `mail_core.dart`; the assistant must never.
library;

export 'mail_core.dart' show MailError, MailItem, MailMaybeSent, MailSecret, MailService;
export 'mail_errors.dart';
export 'mail_providers.dart';
export 'mail_text.dart';
