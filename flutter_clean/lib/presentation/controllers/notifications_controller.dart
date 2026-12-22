// The notification panel's state: the unread count, the loaded notifications and the live
// connection to the server.
import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../core/errors.dart';
import '../../domain/entities/notice.dart';
import '../../domain/repositories/device_services.dart';
import '../../domain/repositories/notifications.dart';
import '../../domain/usecases/notifications/server_connection.dart';
import 'language_controller.dart';

class NotificationsController extends ChangeNotifier {
  NotificationsController(this._connection, this._links, this._lang) {
    _language = _lang.code;
    _lang.addListener(_languageChanged);
  }

  final ServerConnection _connection;
  final LinkLauncher _links;
  final LanguageController _lang;
  late String _language;

  bool panelOpen = false;
  bool unreadOnly = false;
  bool loading = false;

  /// Whether the server can't be reached right now.
  bool offline = false;

  /// Whether the server no longer accepts the access code.
  bool rejected = false;
  int unread = 0;
  ServerUser? user;
  List<Notice> items = const [];
  String? _next;

  bool get connected => _connection.server != null;
  String get address => '${_connection.address ?? ''}';
  bool get hasMore => _next != null;

  /// The server writes sentences in Vietnamese, English and Chinese.
  String get _sentences => switch (_lang.code.split('_').first) { 'vi' => 'vi', 'zh' => 'zh', _ => 'en' };

  // Results that arrive after a disconnect, or after a newer load, are dropped.
  int _session = 0;
  int _load = 0;
  StreamSubscription<int>? _live;
  Timer? _retry;
  int _failures = 0;
  bool _disposed = false;

  /// Starts listening when this computer is connected to a server.
  void start() {
    _stop();
    if (connected) _listen();
  }

  void _stop() {
    _session++;
    _load++;
    _retry?.cancel();
    unawaited(_live?.cancel());
    _live = null;
    _failures = 0;
    offline = rejected = loading = false;
    unread = 0;
    user = null;
    items = const [];
    _next = null;
  }

  Future<void> _listen() async {
    final server = _connection.server!;
    final session = _session;
    try {
      final me = await server.me();
      if (session != _session) return;
      user = me;
    } catch (e) {
      if (session == _session) _lost(e);
      return;
    }
    _live = server.changes().listen(
      (n) {
        _failures = 0;
        offline = false;
        unread = n;
        _tell();
        if (panelOpen) unawaited(refresh());
      },
      onError: _lost,
      onDone: () => _lost(null),
      cancelOnError: true,
    );
  }

  void _lost(Object? e) {
    unawaited(_live?.cancel());
    _live = null;
    if (e is AppError && e.problem == Problem.notificationCodeRejected) {
      rejected = true;
    } else {
      offline = true;
      final wait = Duration(seconds: min(60, 2 << min(_failures++, 5)));
      _retry?.cancel();
      _retry = Timer(wait, _listen);
    }
    _tell();
  }

  void toggle() {
    panelOpen = !panelOpen;
    _tell();
    if (panelOpen) unawaited(refresh());
  }

  void showUnreadOnly(bool value) {
    if (unreadOnly == value) return;
    unreadOnly = value;
    items = const [];
    _next = null;
    _tell();
    unawaited(refresh());
  }

  /// Reloads as much as is shown. Being offline is shown, not thrown.
  Future<void> refresh() => _fetch(min(100, max(30, items.length)), null);
  Future<void> loadMore() async {
    if (_next != null && !loading) await _fetch(30, _next);
  }

  Future<void> _fetch(int limit, String? before) async {
    final server = _connection.server;
    if (server == null) return;
    final load = ++_load;
    loading = true;
    _tell();
    try {
      final page = await server.list(language: _sentences, unreadOnly: unreadOnly, limit: limit, before: before);
      if (load != _load) return;
      items = before == null ? page.items : [...items, ...page.items];
      _next = page.next;
      offline = false;
    } on AppError catch (e) {
      if (load != _load) return;
      if (e.problem == Problem.notificationCodeRejected) {
        rejected = true;
      } else {
        offline = true;
      }
    }
    loading = false;
    _tell();
  }

  /// Opens the original in the browser and marks the group read.
  Future<void> open(Notice n) async {
    if (n.link != null) await _links.open(n.link!);
    if (!n.unread) return;
    items = [for (final x in items) x.id == n.id ? x.asRead() : x];
    unread = max(0, unread - 1);
    _tell();
    await _connection.server?.markRead(n.id); // the server then sends the new count
  }

  Future<void> markAllRead() async {
    if (items.isEmpty) return;
    await _connection.server?.markAllRead(items.first.id);
    await refresh();
  }

  // ---- connections ---------------------------------------------------------------------------

  Future<void> connect(String address, String code) async {
    await _connection.connect(address, code);
    start();
    _tell();
    if (panelOpen) unawaited(refresh());
  }

  Future<void> disconnect() async {
    await _connection.disconnect();
    _stop();
    _tell();
  }

  NotificationServer get _server => _connection.server ?? (throw AppError(Problem.notificationServerUnreachable));

  Future<List<SourceStatus>> sources() => _server.sources();
  Future<List<SourceOption>> sourceOptions(SourceKind kind, SourceSetup setup) => _server.options(kind, setup);
  Future<void> saveSource(SourceKind kind, SourceSetup setup) => _server.saveSource(kind, setup);
  Future<void> removeSource(SourceKind kind) => _server.removeSource(kind);
  Future<void> linkAccount(SourceKind kind, String account, [String password = '']) => _server.linkAccount(kind, account, password);
  Future<void> unlinkAccount(SourceKind kind) => _server.unlinkAccount(kind);

  void _languageChanged() {
    if (_lang.code == _language) return;
    _language = _lang.code;
    if (panelOpen) unawaited(refresh());
  }

  void _tell() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _lang.removeListener(_languageChanged);
    _stop();
    super.dispose();
  }
}
