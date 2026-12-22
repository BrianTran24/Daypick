import '../../../core/errors.dart';
import '../../entities/notice.dart';
import '../../repositories/notifications.dart';

/// Connects this computer to a Notifigrammer server and remembers it.
class ServerConnection {
  ServerConnection._(this._store, this._open, this._login) : _server = _login == null ? null : _open(_login);

  /// An unreadable login means not connected.
  static Future<ServerConnection> open(ServerLoginStore store, OpenNotificationServer server) async {
    ServerLogin? login;
    try {
      login = await store.load();
    } catch (_) {
      // The user connects again.
    }
    return ServerConnection._(store, server, login);
  }

  final ServerLoginStore _store;
  final OpenNotificationServer _open;
  ServerLogin? _login;
  NotificationServer? _server;

  NotificationServer? get server => _server;
  Uri? get address => _login?.url;

  /// Checks the code with the server before saving it.
  Future<void> connect(String address, String code) async {
    final url = webAddress(address);
    check(url != null, Problem.notificationAddressInvalid);
    check(code.trim().isNotEmpty, Problem.notificationCodeRejected);
    final login = ServerLogin(url!, code.trim());
    final server = _open(login);
    await server.me();
    await _store.save(login);
    _login = login;
    _server = server;
  }

  Future<void> disconnect() async {
    await _store.save(null);
    _login = null;
    _server = null;
  }
}

/// An http or https address without a trailing slash, or null.
Uri? webAddress(String text) {
  final u = Uri.tryParse(text.trim());
  if (u == null || !(u.isScheme('http') || u.isScheme('https')) || u.host.isEmpty || u.userInfo.isNotEmpty) return null;
  return Uri(scheme: u.scheme, host: u.host, port: u.hasPort ? u.port : null, path: u.path.replaceFirst(RegExp(r'/+$'), ''));
}

/// Whether passwords sent to [address] could be read on the way.
bool isExposed(String address) {
  final u = webAddress(address);
  return u != null && u.isScheme('http') && !{'localhost', '127.0.0.1', '::1'}.contains(u.host);
}
