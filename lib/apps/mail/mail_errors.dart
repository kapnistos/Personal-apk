/// Turns what mail servers and sockets say into something a person can act on.
library;

import 'package:enough_mail/enough_mail.dart' show MailException, SmtpResponse;

enum MailProblemKind {
  appPasswordNeeded,
  microsoftSignInNeeded,
  wrongPassword,
  bridgeNotRunning,
  serverNotFound,
  unreachable,
  certificate,
  securityMismatch,
  signInExpired,

  /// The server wants fewer connections or less traffic for now.
  busy,
  unknown,
}

class MailProblem implements Exception {
  const MailProblem(this.kind, this.title, this.message, {this.outgoing = false});

  final MailProblemKind kind;
  final String title;
  final String message;

  /// True when sending (SMTP) failed after reading (IMAP) worked.
  final bool outgoing;

  /// The whole thing as one line, for places with room for a single message.
  String get text => '$title. $message';

  /// The connection or the server, not the account: trying again later may be all it takes.
  bool get passing => const {
    MailProblemKind.serverNotFound,
    MailProblemKind.unreachable,
    MailProblemKind.bridgeNotRunning,
    MailProblemKind.busy,
  }.contains(kind);

  @override
  String toString() => text;
}

/// The connection ended while emails were being moved, so nobody can tell whether it happened. They are never lost: a
/// server moves an email whole, or it is copied before the old one is marked.
class MailMaybeMoved extends MailProblem {
  const MailMaybeMoved(String place)
    : super(
        MailProblemKind.unreachable,
        'The connection dropped halfway',
        'The email is where it was, in $place, or in both. The list shows it once it is loaded again.',
      );
}

bool _any(String s, List<String> needles) => needles.any(s.contains);

/// Explains [error] for an account with [provider] (gmail, outlook, proton, icloud, yahoo or imap) on
/// [host]:[port]. [outgoing] says the error came from the sending server, and [saved] that the password is one that
/// was accepted before.
MailProblem describeMailError(
  Object error, {
  required String provider,
  required String host,
  required int port,
  bool outgoing = false,
  bool oauth = false,
  bool saved = false,
}) {
  if (error is MailProblem) return error;
  // Mail errors carry their stack trace, and its lines name functions such as "authenticate", which would turn a
  // server that is slow into a wrong password.
  final text = switch (error) {
    MailException(details: final SmtpResponse r) => '${r.code} ${error.message}',
    _ => '$error',
  };
  final said = text.split(RegExp(r'#0 {2,}')).first.trim();
  final r = said.toLowerCase();
  final where = outgoing ? 'the sending server' : 'the mail server';
  MailProblem p(MailProblemKind k, String title, String message) => MailProblem(k, title, message, outgoing: outgoing);

  final renewing = r.contains('unable to refresh token');
  if (renewing && _any(r, ['host lookup', 'socketexception', 'clientexception', 'not answering', 'answered 5'])) {
    return p(
      MailProblemKind.unreachable,
      'Can\'t reach Microsoft',
      'Your sign-in could not be renewed just now. Check that you\'re online and try again.',
    );
  }
  if (renewing || _any(r, ['invalid_grant', 'aadsts70008', 'aadsts50173'])) {
    return p(
      MailProblemKind.signInExpired,
      'Microsoft sign-in expired',
      'Open the account and sign in with Microsoft again.',
    );
  }

  if (_any(r, [
    'certificate_verify_failed',
    'certificate verify failed',
    'bad certificate',
    'certificate has expired',
  ])) {
    return p(
      MailProblemKind.certificate,
      'Security certificate not trusted',
      provider == 'proton'
          ? 'Ember accepts Bridge\'s own certificate only when Bridge runs on this computer or your home network. '
                'Check the server address under Advanced.'
          : '$host showed a certificate Ember can\'t verify, so it didn\'t send your password. '
                'Check the server name under Advanced.',
    );
  }

  if (_any(r, [
    'wrong_version_number',
    'wrong version number',
    'starttls is not supported',
    'handshakeexception',
    'handshake error',
    'connection terminated during handshake',
    'unknown protocol',
    'no server greeting',
  ])) {
    return p(
      MailProblemKind.securityMismatch,
      'Security setting doesn\'t match',
      'The server on port $port expects a different security setting. Under Advanced, switch between SSL and '
          'STARTTLS. Ports 993 and 465 usually use SSL, ports 143, 587 and Proton Bridge use STARTTLS.',
    );
  }

  // Before the password: Gmail answers a sign-in with these too, and a new password would not help.
  if (_any(r, [
        'too many simultaneous',
        'too many connections',
        'too many open',
        'too many login',
        'maximum number of connections',
        'connection limit',
        'bandwidth limit',
        'rate limit',
        'throttl',
        'try again later',
        'temporar',
        '[limit]',
        '[inuse]',
        '[unavailable]',
      ]) &&
      !_any(r, ['invalid credentials', 'authenticationfailed'])) {
    return p(
      MailProblemKind.busy,
      'The mail server is busy',
      '$host doesn\'t take more questions right now. This often happens when several mail apps are open at once. '
          'Wait a few minutes and try again.',
    );
  }

  final appPasswordText = _any(r, [
    'application-specific password',
    'application specific password',
    'app password',
    '5.7.9',
    'webloginrequired',
    'web login required',
  ]);
  final authFailed =
      appPasswordText ||
      _any(r, [
        'authenticat',
        'credential',
        'login fail',
        'logon fail',
        'invalid login',
        'login denied',
        'password',
        '535 ',
        '535-',
        'access denied',
        'not accepted',
      ]);
  if (authFailed) {
    if (oauth) {
      return p(
        MailProblemKind.signInExpired,
        'Microsoft didn\'t accept the sign-in',
        'Sign in with Microsoft again. If it keeps failing, check that IMAP is turned on for this mailbox.',
      );
    }
    if (saved && const {'gmail', 'yahoo', 'icloud'}.contains(provider)) {
      final (who, account) = switch (provider) {
        'gmail' => ('Google', 'Google'),
        'yahoo' => ('Yahoo', 'Yahoo'),
        _ => ('Apple', 'Apple Account'),
      };
      return p(
        MailProblemKind.appPasswordNeeded,
        '$who no longer accepts the app password',
        'It was removed, or it ended because your $account password changed. Make a new one and fill it in for this '
            'account in Ember.',
      );
    }
    switch (provider) {
      case 'gmail':
        return p(
          MailProblemKind.appPasswordNeeded,
          'Google wants an app password',
          'Your normal Google password doesn\'t work here. Turn on 2-Step Verification, create an app password '
              'and paste its 16 letters. If you already did, check the email address.',
        );
      case 'yahoo':
        return p(
          MailProblemKind.appPasswordNeeded,
          'Yahoo wants an app password',
          'Create an app password in Yahoo Account Security and paste it here, instead of your normal password.',
        );
      case 'icloud':
        return p(
          MailProblemKind.appPasswordNeeded,
          'Apple wants an app-specific password',
          'Create one in your Apple Account under Sign-In and Security, and paste it here with its dashes.',
        );
      case 'outlook':
        return p(
          MailProblemKind.microsoftSignInNeeded,
          'Microsoft didn\'t accept the password',
          'Most Outlook and Hotmail accounts no longer allow passwords in other apps. Use Microsoft sign-in instead.',
        );
      case 'proton':
        return p(
          MailProblemKind.wrongPassword,
          'Bridge didn\'t accept the password',
          'Use the password Proton Mail Bridge shows for this account, not your Proton password. '
              'The email must match the one in Bridge too.',
        );
    }
    if (appPasswordText) {
      return p(
        MailProblemKind.appPasswordNeeded,
        'An app password is needed',
        'Your provider wants an app password for other apps. Create one in its security settings and paste it here.',
      );
    }
    if (saved) {
      return p(
        MailProblemKind.wrongPassword,
        'The password is no longer accepted',
        '$host said no to the saved password. It may have changed. Fill in the new one for this account in Ember.',
      );
    }
    return p(
      MailProblemKind.wrongPassword,
      'Wrong email or password',
      '$host said no to this email and password. Check both. Some providers want an app password instead.',
    );
  }

  final notFound = _any(r, [
    'failed host lookup',
    'no address associated',
    'nodename nor servname',
    'name or service not known',
    'no such host',
    'host not found',
    'errno = 11001)',
    'errno = 7)',
    'errno = 8)',
  ]);
  final unreachable =
      notFound ||
      _any(r, [
        'connection refused',
        'errno = 111',
        'errno = 61',
        'errno = 10061',
        'network is unreachable',
        'no route to host',
        'connection reset',
        'timed out',
        'timeout',
        'errno = 10060',
        'connection closed',
        'connection lost',
        'client disconnected',
        'socketexception',
        'before server greeting',
      ]);
  if (provider == 'proton' && unreachable) {
    return p(
      MailProblemKind.bridgeNotRunning,
      'Proton Mail Bridge isn\'t answering',
      'Open Bridge on this computer and check that you\'re signed in. If Bridge shows other port numbers than '
          '$port, enter them under Advanced.',
    );
  }
  if (notFound) {
    return p(
      MailProblemKind.serverNotFound,
      'Server not found',
      'Ember couldn\'t find "$host". Check the spelling under Advanced, and that you\'re online.',
    );
  }
  if (unreachable) {
    return p(
      MailProblemKind.unreachable,
      'Can\'t reach $where',
      '$host on port $port didn\'t answer. Check that you\'re online and that the port is right.',
    );
  }

  if (r.contains('unable to download message')) {
    return p(
      MailProblemKind.unknown,
      'This email isn\'t in your inbox any more',
      'It was moved or deleted somewhere else. Pull down in Mail to load the list again.',
    );
  }

  var raw = said.replaceFirst(RegExp(r'^(MailException|Exception):\s*'), '').trim();
  // The library puts its own name for the connection in front, which is "null".
  raw = raw.split('\n').first.replaceFirst(RegExp(r'(SMTP-)?null:\s*'), '');
  if (raw.length > 160) raw = '${raw.substring(0, 160)}…';
  // The server's own words, for example about an address that doesn't exist.
  if (outgoing && RegExp(r'^[45]\d\d[ -]').hasMatch(said)) {
    return p(MailProblemKind.unknown, 'The mail server refused it', raw);
  }
  // An account that worked before was connected when the server said this.
  final title = saved ? 'The mail server had a problem' : 'Couldn\'t connect';
  return p(MailProblemKind.unknown, title, raw.isEmpty ? 'Something went wrong. Try again.' : raw);
}
