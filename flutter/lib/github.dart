// Port of windows/app/github.cjs: GitHub device-flow sign-in and the small part of the REST API
// Daypick uses. Every response is checked before use.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'model.dart';

const api = 'https://api.github.com';

final _sha = RegExp(r'^[0-9a-f]{40}$');
bool sha(dynamic s) => s is String && _sha.hasMatch(s);

String repoName(dynamic input) {
  var name = '$input'.trim();
  name = name.replaceFirst(RegExp(r'^(https://github\.com/|git@github\.com:)', caseSensitive: false), '');
  name = name.replaceFirst(RegExp(r'/$'), '');
  name = name.replaceFirst(RegExp(r'\.git$', caseSensitive: false), '');
  final ok = RegExp(r'^[a-z0-9][a-z0-9-]{0,38}/[a-z0-9_.-]{1,100}$', caseSensitive: false).hasMatch(name) &&
      !['.', '..'].contains(name.split('/')[1]);
  check(ok, 'Enter the GitHub owner/repository name.');
  return name.toLowerCase();
}

J person(dynamic u) {
  check(member(u), 'Invalid GitHub account.');
  return {'id': u['id'], 'login': u['login']};
}

const _statusText = {
  401: 'Your GitHub sign-in has expired. Sign in again.',
  403: 'GitHub denied access. Check permissions, organization authorization or rate limits.',
  404: 'Repository not found, or you don’t have read access.',
  409: 'The repository isn’t initialized or has changed. For an empty repository, add a README first.',
  422: 'The repository has been updated or the action isn’t available. Refresh and try again.',
  429: 'Too many GitHub requests. Try again later.',
};

/// Sends one request and returns the decoded JSON body (null for 204, or for 404 when [missing]).
Future<dynamic> request(
  http.Client client,
  String url, {
  String method = 'GET',
  Map<String, String> headers = const {},
  Object? body,
  bool missing = false,
}) async {
  http.Response res;
  try {
    final req = http.Request(method, Uri.parse(url))..followRedirects = false;
    req.headers.addAll(headers);
    if (body is String) {
      req.body = body;
    } else if (body is Map<String, String>) {
      req.bodyFields = body;
    }
    res = await http.Response.fromStream(await client.send(req).timeout(const Duration(seconds: 45)));
  } catch (_) {
    throw AppError('Unable to reach GitHub. Check your network and the repository address, then try again later.');
  }
  if (res.statusCode == 404 && missing) return null;
  if (res.statusCode < 200 || res.statusCode > 299) {
    throw AppError(_statusText[res.statusCode] ?? 'GitHub request failed (HTTP ${res.statusCode}).');
  }
  if (res.statusCode == 204 || res.body.isEmpty) return null;
  return decodeJson(utf8.decode(res.bodyBytes));
}

class DeviceLogin {
  DeviceLogin(this.client, this.http_);
  final String client;
  final http.Client http_;
  String? device;
  int until = 0;
  int interval = 0;
  int next = 0;

  Future<dynamic> _post(String path, Map<String, String> fields) => request(
        http_,
        'https://github.com/login/$path',
        method: 'POST',
        headers: {'Accept': 'application/json'},
        body: {'client_id': client, ...fields},
      );

  int _now() => DateTime.now().millisecondsSinceEpoch;

  Future<Map<String, dynamic>> start() async {
    final r = await _post('device/code', {'scope': 'repo read:org'});
    check(
      r is Map &&
          r['verification_uri'] == 'https://github.com/login/device' &&
          r['device_code'] is String &&
          r['user_code'] is String &&
          r['interval'] is int &&
          r['interval'] >= 1 &&
          r['expires_in'] is int &&
          r['expires_in'] > r['interval'],
      'GitHub can’t start sign-in right now.',
    );
    device = r['device_code'];
    until = _now() + 1000 * (r['expires_in'] as int);
    interval = 1000 * (r['interval'] as int);
    next = _now() + interval;
    return {'code': r['user_code'], 'wait': interval};
  }

  /// Returns {'wait': ms} while authorization is pending, or {'token': ...} when it is granted.
  Future<Map<String, dynamic>> poll() async {
    check(device != null && _now() < until, 'The sign-in expired. Try again.');
    if (_now() < next) return {'wait': next - _now()};
    final r = await _post('oauth/access_token', {
      'device_code': device!,
      'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
    });
    check(r is Map, 'Sign-in was canceled, expired, or didn’t grant the required permissions.');
    if (['slow_down', 'authorization_pending'].contains(r['error'])) {
      if (r['error'] == 'slow_down') {
        final asked = r['interval'] is num ? (r['interval'] as num).toInt() * 1000 : 0;
        interval = interval + 5000 > asked ? interval + 5000 : asked;
      }
      next = _now() + interval;
      return {'wait': interval};
    }
    device = null;
    final scopes = '${r['scope']}'.split(RegExp(r'[,\s]+'));
    check(
      r['access_token'] is String &&
          r['access_token'].isNotEmpty &&
          '${r['token_type']}'.toLowerCase() == 'bearer' &&
          scopes.contains('repo') &&
          scopes.any((s) => ['read:org', 'write:org', 'admin:org'].contains(s)),
      'Sign-in was canceled, expired, or didn’t grant the required permissions.',
    );
    return {'token': r['access_token']};
  }
}

class GitHub {
  GitHub(this.token, this.client) {
    check(token != null && token!.isNotEmpty, 'Sign in to GitHub first.');
  }
  final String? token;
  final http.Client client;

  Future<dynamic> call(String path, {String method = 'GET', Object? body, bool missing = false}) => request(
        client,
        api + path,
        method: method,
        headers: {
          'Authorization': 'Bearer $token',
          'User-Agent': 'Daypick-Flutter',
          'Accept': 'application/vnd.github+json',
          'Content-Type': 'application/json',
        },
        body: body == null ? null : jsonEncode(body),
        missing: missing,
      );

  Future<List> list(String path) async {
    final all = [];
    for (var i = 1; i <= 100; i++) {
      final batch = await call('$path${path.contains('?') ? '&' : '?'}per_page=100&page=$i');
      check(batch is List);
      all.addAll(batch);
      if (batch.length < 100) return all;
    }
    throw AppError('The list is too long. Manage it on GitHub.');
  }

  Future<J> me() async => person(await call('/user'));

  Future<List<J>> invitations() async {
    final rows = await list('/user/repository_invitations');
    return [
      for (final i in rows)
        {
          'id': i['id'],
          'repo': repoName(i['repository']['full_name']),
          'from': i['inviter']?['login'],
        }
    ];
  }

  Future<void> answer(dynamic id, String? repo, bool accept) async {
    check((await invitations()).any((i) => i['id'] == id && i['repo'] == repo), 'The invitation has changed.');
    await call('/user/repository_invitations/$id', method: accept ? 'PATCH' : 'DELETE');
  }

  Future<String> create(String name) async {
    check(RegExp(r'^[A-Za-z0-9_-][A-Za-z0-9_.-]{0,99}$').hasMatch(name),
        'Repository names can only use letters, digits, dots, underscores and hyphens.');
    final r = await call('/user/repos', method: 'POST', body: {'name': name, 'private': true, 'auto_init': true});
    return repoName(r['full_name']);
  }

  GitRepo repo(String name) => GitRepo(this, repoName(name));
}

class GitRepo {
  GitRepo(this._client, this.name);
  final GitHub _client;
  final String name;

  Future<dynamic> call(String path, {String method = 'GET', Object? body, bool missing = false}) =>
      _client.call('/repos/$name$path', method: method, body: body, missing: missing);

  Future<J> info() async {
    final r = await call('');
    check(r is Map && repoName(r['full_name']) == name && isInt(r['id']),
        'The repository address has changed. Check it again.');
    return {
      'name': name,
      'id': r['id'],
      'private': r['private'],
      'admin': r['permissions']?['admin'] == true,
      'write': r['permissions']?['push'] == true && r['archived'] != true,
    };
  }

  Future<List<J>> people() async {
    final rows = <J>[];
    for (var page = 1; page <= 100; page++) {
      final list = await call('/collaborators?per_page=100&page=$page');
      check(list is List);
      for (final m in list) {
        rows.add({...person(m), 'role': m['role_name']});
      }
      if (list.length < 100) return rows;
    }
    throw AppError('Too many collaborators.');
  }

  Future<void> invite(String login, dynamic id) async {
    final info = await this.info();
    check(info['id'] == id && info['admin'] == true && info['write'] == true,
        'Only repository admins can invite members.');
    check(RegExp(r'^[A-Za-z0-9][A-Za-z0-9-]{0,38}$').hasMatch(login), 'Enter a valid GitHub username.');
    final existing = await call('/collaborators/$login/permission', missing: true);
    check(existing == null || existing['permission'] == 'none',
        'This user already has repository access. Their role was not changed.');
    await call('/collaborators/$login', method: 'PUT', body: {'permission': 'push'});
  }

  /// The commit the encrypted sync branch points to, or '' if the branch doesn't exist yet.
  Future<String> head() async {
    final r = await call('/git/ref/heads/daypick-sync', missing: true);
    if (r == null) return '';
    check(r['ref'] == 'refs/heads/daypick-sync' && r['object']['type'] == 'commit' && sha(r['object']['sha']));
    return r['object']['sha'];
  }

  Future<Uint8List> read(String rev) async {
    check(sha(rev));
    final c = await call('/git/commits/$rev');
    check(c['sha'] == rev && sha(c['tree']['sha']));
    final tree = await call('/git/trees/${c['tree']['sha']}');
    final entries = tree['tree'] as List;
    check(
      tree['truncated'] != true &&
          entries.length == 1 &&
          entries[0]['path'] == 'daypick.enc' &&
          entries[0]['mode'] == '100644' &&
          entries[0]['type'] == 'blob' &&
          sha(entries[0]['sha']) &&
          entries[0]['size'] is int &&
          entries[0]['size'] <= 33554432,
      'The sync branch contains other files or doesn’t match the expected format. The operation was stopped.',
    );
    final f = entries[0];
    final blob = await call('/git/blobs/${f['sha']}');
    check(blob['encoding'] == 'base64' && blob['sha'] == f['sha']);
    final bytes = base64.decode((blob['content'] as String).replaceAll(RegExp(r'\s'), ''));
    check(bytes.length == f['size']);
    return Uint8List.fromList(bytes);
  }

  Future<String> stage(Uint8List bytes, String? parent) async {
    check((parent == null || parent.isEmpty || sha(parent)) && bytes.length > 4 && utf8.decode(bytes.sublist(0, 4)) == 'DPK1');
    final blob = await call('/git/blobs', method: 'POST', body: {'encoding': 'base64', 'content': base64.encode(bytes)});
    check(sha(blob['sha']));
    final tree = await call('/git/trees', method: 'POST', body: {
      'tree': [
        {'mode': '100644', 'type': 'blob', 'path': 'daypick.enc', 'sha': blob['sha']}
      ]
    });
    check(sha(tree['sha']));
    const actor = {'name': 'Daypick', 'email': 'sync@daypick.invalid'};
    final c = await call('/git/commits', method: 'POST', body: {
      'message': 'Encrypted snapshot',
      'tree': tree['sha'],
      'parents': (parent == null || parent.isEmpty) ? [] : [parent],
      'author': actor,
      'committer': actor,
    });
    check(sha(c['sha']));
    return c['sha'];
  }

  /// Moves the encrypted branch to [next], only if it still points at [base].
  Future<void> publish(String next, String base) async {
    check(sha(next) && (await head()) == base, 'The repository has changed. Sync again.');
    // Only advance the encrypted branch. A racing sibling commit cannot be fast-forwarded.
    if (base.isEmpty) {
      await call('/git/refs', method: 'POST', body: {'ref': 'refs/heads/daypick-sync', 'sha': next});
    } else {
      await call('/git/refs/heads/daypick-sync', method: 'PATCH', body: {'sha': next, 'force': false});
    }
  }
}
