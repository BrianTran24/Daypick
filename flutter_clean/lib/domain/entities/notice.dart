// Notifications gathered by the Notifigrammer server, and the sources it reads.

/// Where the server is and the access code this person was given.
class ServerLogin {
  const ServerLogin(this.url, this.code);
  final Uri url;
  final String code;
}

class ServerUser {
  const ServerUser(this.name, {required this.admin});
  final String name;

  /// Whether this person may set up sources.
  final bool admin;
}

/// Part of a sentence. Names of people, things and places are emphasized.
class NoticePart {
  const NoticePart(this.text, {this.strong = false});
  final String text;
  final bool strong;
}

/// One group of notifications, such as everyone who commented on one bug today.
class Notice {
  const Notice({required this.id, required this.source, required this.parts, required this.unread, required this.time, this.link});
  final int id;
  final String source;
  final List<NoticePart> parts;
  final bool unread;
  final DateTime time;

  /// The original, or null when it can't be opened.
  final Uri? link;

  Notice asRead() => Notice(id: id, source: source, parts: parts, unread: false, time: time, link: link);
}

class NoticePage {
  const NoticePage(this.items, this.next);
  final List<Notice> items;

  /// Passed back to get older ones; null at the end.
  final String? next;
}

enum SourceKind {
  zentao('ZenTao'),
  discord('Discord');

  const SourceKind(this.label);
  final String label;
}

/// A ZenTao product or Discord channel.
class SourceOption {
  const SourceOption(this.id, this.name);
  final String id, name;
}

/// How a source is connected. The server never returns [secret]; leaving it empty keeps the stored one.
class SourceSetup {
  const SourceSetup({this.url = '', this.account = '', this.timezone = '', this.secret = '', this.watch = const []});
  final String url, account, timezone, secret;
  final List<SourceOption> watch;

  SourceSetup watching(List<SourceOption> watch) =>
      SourceSetup(url: url, account: account, timezone: timezone, secret: secret, watch: watch);
}

class SourceStatus {
  const SourceStatus(this.kind, {required this.connected, required this.failing, required this.account, this.setup, this.error = ''});
  final SourceKind kind;
  final bool connected, failing;

  /// This person's own account in the source; empty when not linked.
  final String account;

  /// Only administrators get these two.
  final SourceSetup? setup;
  final String error;
}
