import 'dart:convert';
import 'dart:io';

import 'package:daypick/core/errors.dart';
import 'package:daypick/data/notifications/http_notification_server.dart';
import 'package:daypick/data/notifications/secure_server_login_store.dart';
import 'package:daypick/domain/entities/notice.dart';
import 'package:daypick/domain/usecases/notifications/server_connection.dart';
import 'package:flutter_test/flutter_test.dart';

import 'workspace_store_test.dart' show MemoryVault;

void main() {
  late HttpServer http;
  late HttpNotificationServer server;
  late void Function(HttpRequest) answer;

  setUp(() async {
    http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    http.listen((r) => answer(r));
    server = HttpNotificationServer(ServerLogin(Uri.parse('http://127.0.0.1:${http.port}/notify'), 'code-1'));
  });
  tearDown(() => http.close(force: true));

  void reply(HttpRequest r, int status, Object body) {
    r.response
      ..statusCode = status
      ..write(jsonEncode(body))
      ..close();
  }

  Matcher fails(Problem p) => throwsA(isA<AppError>().having((e) => e.problem, 'problem', p));

  test('lists notifications and only keeps web links', () async {
    late Uri asked;
    late String? auth;
    Map item(int id, String url) => {
          'id': id,
          'source': 'zentao',
          'segments': [
            {'role': 'subject', 'text': 'Binh'},
            {'role': 'text', 'text': ' assigned '},
          ],
          'unread': 1,
          'occurred_at': '2026-12-22T03:00:00Z',
          'url': url,
        };
    answer = (r) {
      asked = r.uri;
      auth = r.headers.value('authorization');
      reply(r, 200, {
        'items': [item(2, 'https://zentao.test/bug-view-1.html'), item(1, 'file:///c:/x.exe')],
        'next_cursor': 'abc',
      });
    };
    final page = await server.list(language: 'vi', unreadOnly: true, before: 'c+/=');
    expect(asked.path, '/notify/api/v1/notifications');
    expect(asked.queryParameters, {'locale': 'vi', 'limit': '30', 'unread': 'true', 'cursor': 'c+/='});
    expect(auth, 'Bearer code-1');
    expect(page.next, 'abc');
    expect(page.items.first.link, Uri.parse('https://zentao.test/bug-view-1.html'));
    expect(page.items.first.parts.map((p) => p.strong), [true, false]);
    expect(page.items.last.link, isNull);
  });

  test('turns refusals into problems', () async {
    var status = 401;
    Object body = {'error': 'x'};
    answer = (r) => reply(r, status, body);
    await expectLater(server.me(), fails(Problem.notificationCodeRejected));
    status = 403;
    await expectLater(server.removeSource(SourceKind.zentao), fails(Problem.notificationAdminOnly));
    status = 422;
    body = {'error': 'x', 'code': 'source_taken'};
    await expectLater(server.linkAccount(SourceKind.zentao, 'a', 'b'), fails(Problem.sourceAccountTaken));
    status = 502;
    body = 'proxy page';
    await expectLater(server.me(), fails(Problem.notificationServerFailed));
    status = 200;
    await expectLater(server.me(), fails(Problem.notificationServerUnreachable));
  });

  test('does not follow redirects with the access code', () async {
    var calls = 0;
    answer = (r) {
      calls++;
      r.response
        ..statusCode = 302
        ..headers.set('location', 'http://127.0.0.1:${http.port}/elsewhere')
        ..close();
    };
    await expectLater(server.me(), fails(Problem.notificationServerFailed));
    expect(calls, 1);
  });

  test('reads the live count until the connection closes', () async {
    answer = (r) async {
      r.response.headers.contentType = ContentType('text', 'event-stream');
      r.response.write('event: count\ndata: {"unread":2}\n\n: ping\n\n');
      await r.response.flush();
      r.response.write('data: {"unread":3}\n\n');
      await r.response.close();
    };
    expect(await server.changes().toList(), [2, 3]);
  });

  test('remembers the login in the vault and forgets it', () async {
    final store = SecureServerLoginStore(MemoryVault());
    expect(await store.load(), isNull);
    await store.save(ServerLogin(Uri.parse('https://n.test/a'), 'c'));
    final saved = await store.load();
    expect('${saved!.url} ${saved.code}', 'https://n.test/a c');
    await store.save(null);
    expect(await store.load(), isNull);
  });

  test('accepts only web addresses and knows which are exposed', () {
    expect('${webAddress(' https://n.test:8443/a/ ')}', 'https://n.test:8443/a');
    for (final bad in ['', 'n.test', 'ftp://n.test', 'https://', 'https://user@n.test']) {
      expect(webAddress(bad), isNull, reason: bad);
    }
    expect(isExposed('http://n.test'), isTrue);
    expect(isExposed('https://n.test'), isFalse);
    expect(isExposed('http://localhost:8090'), isFalse);
  });
}
