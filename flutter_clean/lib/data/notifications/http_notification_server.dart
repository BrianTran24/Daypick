import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/errors.dart';
import '../../domain/entities/notice.dart';
import '../../domain/repositories/notifications.dart';

/// Talks to notifigrammer/server.
class HttpNotificationServer implements NotificationServer {
  HttpNotificationServer(this._login, [http.Client? client]) : _client = client ?? http.Client();
  final ServerLogin _login;
  final http.Client _client;

  /// The server checks a source for up to 25 seconds while the user waits.
  static const _timeout = Duration(seconds: 40);

  /// The server sends something at least every 25 seconds.
  static const _silence = Duration(seconds: 60);

  static const _problems = {
    'source_address': Problem.sourceAddressInvalid,
    'source_sign_in': Problem.sourceSignInFailed,
    'source_secret': Problem.sourceSecretNeeded,
    'source_denied': Problem.sourceAccessDenied,
    'source_unreachable': Problem.sourceUnreachable,
    'source_user': Problem.sourceUserNotFound,
    'source_taken': Problem.sourceAccountTaken,
    'source_watch': Problem.sourceWatchNeeded,
    'source_missing': Problem.sourceNotConnected,
    'source_timezone': Problem.sourceTimezoneInvalid,
  };

  @override
  Future<ServerUser> me() async {
    final m = await _call('GET', '/me');
    return _read(() => ServerUser(m['name'] as String, admin: m['admin'] as bool));
  }

  @override
  Stream<int> changes() async* {
    final http.StreamedResponse res;
    try {
      res = await _client.send(_request('GET', '/notifications/stream')).timeout(_timeout);
    } catch (_) {
      throw AppError(Problem.notificationServerUnreachable);
    }
    if (res.statusCode != 200) {
      await res.stream.listen((_) {}).cancel();
      _refuse(res.statusCode, '');
    }
    try {
      await for (final line in res.stream.timeout(_silence).transform(utf8.decoder).transform(const LineSplitter())) {
        if (line.startsWith('data: ')) yield (jsonDecode(line.substring(6)) as Map)['unread'] as int;
      }
    } catch (_) {
      throw AppError(Problem.notificationServerUnreachable);
    }
  }

  @override
  Future<NoticePage> list({required String language, bool unreadOnly = false, int limit = 30, String? before}) async {
    final m = await _call('GET', '/notifications', query: {
      'locale': language,
      'limit': '$limit',
      if (unreadOnly) 'unread': 'true',
      if (before != null) 'cursor': before,
    });
    return _read(() => NoticePage([for (final n in m['items'] as List) _notice(n as Map)], m['next_cursor'] as String?));
  }

  Notice _notice(Map n) {
    final link = Uri.tryParse(n['url'] as String? ?? '');
    return Notice(
      id: n['id'] as int,
      source: n['source'] as String,
      parts: [for (final s in n['segments'] as List) NoticePart(s['text'] as String, strong: s['role'] != 'text')],
      unread: (n['unread'] as int) > 0,
      time: DateTime.parse(n['occurred_at'] as String).toLocal(),
      // Only web pages are ever opened.
      link: link != null && (link.isScheme('http') || link.isScheme('https')) ? link : null,
    );
  }

  @override
  Future<void> markRead(int id) => _call('POST', '/notifications/$id/read');

  @override
  Future<void> markAllRead(int upTo) => _call('POST', '/notifications/read-all', body: {'up_to_id': upTo});

  @override
  Future<List<SourceStatus>> sources() async {
    final m = await _call('GET', '/sources');
    return _read(() => [
          for (final s in m['sources'] as List)
            for (final kind in SourceKind.values.where((k) => k.name == s['type']))
              SourceStatus(
                kind,
                connected: s['connected'] as bool,
                failing: s['failing'] as bool,
                account: s['account'] as String,
                error: s['error'] as String? ?? '',
                setup: s['settings'] == null ? null : _setup(s['settings'] as Map),
              ),
        ]);
  }

  SourceSetup _setup(Map m) => SourceSetup(
        url: m['url'] as String? ?? '',
        account: m['account'] as String? ?? '',
        timezone: m['timezone'] as String? ?? '',
        watch: _options(m['watch']),
      );

  List<SourceOption> _options(dynamic list) => [for (final o in list as List? ?? []) SourceOption(o['id'] as String, o['name'] as String)];

  @override
  Future<List<SourceOption>> options(SourceKind kind, SourceSetup setup) async {
    final m = await _call('POST', '/sources/${kind.name}/options', body: _encode(setup));
    return _read(() => _options(m['options']));
  }

  @override
  Future<void> saveSource(SourceKind kind, SourceSetup setup) => _call('PUT', '/sources/${kind.name}', body: _encode(setup));

  @override
  Future<void> removeSource(SourceKind kind) => _call('DELETE', '/sources/${kind.name}');

  @override
  Future<void> linkAccount(SourceKind kind, String account, String password) =>
      _call('PUT', '/sources/${kind.name}/account', body: {'account': account, 'password': password});

  @override
  Future<void> unlinkAccount(SourceKind kind) => _call('DELETE', '/sources/${kind.name}/account');

  Map<String, dynamic> _encode(SourceSetup s) => {
        'url': s.url,
        'account': s.account,
        'timezone': s.timezone,
        'secret': s.secret,
        'watch': [
          for (final o in s.watch) {'id': o.id, 'name': o.name}
        ],
      };

  http.Request _request(String method, String path, {Map<String, String>? query, Object? body}) {
    final base = Uri.parse('${_login.url}/api/v1$path');
    final r = http.Request(method, query == null ? base : base.replace(queryParameters: query))
      ..followRedirects = false // the access code must not follow to another address
      ..headers['Authorization'] = 'Bearer ${_login.code}';
    if (body != null) {
      r.headers['Content-Type'] = 'application/json';
      r.body = jsonEncode(body);
    }
    return r;
  }

  Future<Map> _call(String method, String path, {Map<String, String>? query, Object? body}) async {
    final http.Response res;
    try {
      res = await http.Response.fromStream(await _client.send(_request(method, path, query: query, body: body))).timeout(_timeout);
    } catch (_) {
      throw AppError(Problem.notificationServerUnreachable);
    }
    if (res.statusCode == 204) return const {};
    if (res.statusCode == 200) return _read(() => jsonDecode(utf8.decode(res.bodyBytes)) as Map);
    var code = '';
    try {
      code = (jsonDecode(utf8.decode(res.bodyBytes)) as Map)['code'] as String? ?? '';
    } catch (_) {
      // Not from the server's own code, for example a proxy's error page.
    }
    _refuse(res.statusCode, code);
  }

  Never _refuse(int status, String code) {
    final known = _problems[code];
    if (known != null) throw AppError(known);
    throw switch (status) {
      401 => AppError(Problem.notificationCodeRejected),
      403 => AppError(Problem.notificationAdminOnly),
      _ => AppError(Problem.notificationServerFailed, '$status'),
    };
  }

  T _read<T>(T Function() parse) {
    try {
      return parse();
    } catch (_) {
      throw AppError(Problem.notificationServerUnreachable);
    }
  }
}
