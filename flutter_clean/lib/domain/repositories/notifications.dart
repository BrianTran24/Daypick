import '../entities/notice.dart';

/// Keeps the server address and access code on this computer, outside the workspace.
abstract interface class ServerLoginStore {
  Future<ServerLogin?> load();

  /// Null forgets the login.
  Future<void> save(ServerLogin? login);
}

/// The Notifigrammer server, signed in as one person. Failures are AppErrors.
abstract interface class NotificationServer {
  Future<ServerUser> me();

  /// Emits the unread count now and whenever something changes. Ends or fails when the connection is lost.
  Stream<int> changes();

  /// [language] is vi, en or zh.
  Future<NoticePage> list({required String language, bool unreadOnly = false, int limit = 30, String? before});
  Future<void> markRead(int id);
  Future<void> markAllRead(int upTo);

  Future<List<SourceStatus>> sources();
  Future<List<SourceOption>> options(SourceKind kind, SourceSetup setup);
  Future<void> saveSource(SourceKind kind, SourceSetup setup);
  Future<void> removeSource(SourceKind kind);

  /// Links this person's own account. The password is only used to confirm it.
  Future<void> linkAccount(SourceKind kind, String account, String password);
  Future<void> unlinkAccount(SourceKind kind);
}

typedef OpenNotificationServer = NotificationServer Function(ServerLogin login);
