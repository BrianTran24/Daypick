// GitHub device-flow sign-in.
import 'package:http/http.dart' as http;

import '../../core/errors.dart';
import '../../domain/entities/github.dart';
import '../../domain/repositories/github_gateway.dart';
import 'http_client.dart';

const _refused = 'Sign-in was canceled, expired, or didn’t grant the required permissions.';

class GitHubDeviceSignIn implements DeviceSignIn {
  GitHubDeviceSignIn(this.clientId, this.client);

  final String clientId;
  final http.Client client;
  String? _device;
  int _until = 0;
  int _interval = 0;
  int _next = 0;

  Future<dynamic> _post(String path, Map<String, String> fields) => sendRequest(
        client,
        'https://github.com/login/$path',
        method: 'POST',
        headers: {'Accept': 'application/json'},
        body: {'client_id': clientId, ...fields},
      );

  int _now() => DateTime.now().millisecondsSinceEpoch;

  @override
  Future<DeviceCode> start() async {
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
    _device = r['device_code'];
    _until = _now() + 1000 * (r['expires_in'] as int);
    _interval = 1000 * (r['interval'] as int);
    _next = _now() + _interval;
    return DeviceCode(r['user_code'] as String, Duration(milliseconds: _interval));
  }

  @override
  Future<SignInPoll> poll() async {
    check(_device != null && _now() < _until, 'The sign-in expired. Try again.');
    if (_now() < _next) return SignInPoll.wait(Duration(milliseconds: _next - _now()));
    final r = await _post('oauth/access_token', {
      'device_code': _device!,
      'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
    });
    check(r is Map, _refused);
    if (['slow_down', 'authorization_pending'].contains(r['error'])) {
      if (r['error'] == 'slow_down') {
        final asked = r['interval'] is num ? (r['interval'] as num).toInt() * 1000 : 0;
        _interval = _interval + 5000 > asked ? _interval + 5000 : asked;
      }
      _next = _now() + _interval;
      return SignInPoll.wait(Duration(milliseconds: _interval));
    }
    _device = null;
    final scopes = '${r['scope']}'.split(RegExp(r'[,\s]+'));
    check(
      r['access_token'] is String &&
          (r['access_token'] as String).isNotEmpty &&
          '${r['token_type']}'.toLowerCase() == 'bearer' &&
          scopes.contains('repo') &&
          scopes.any((s) => ['read:org', 'write:org', 'admin:org'].contains(s)),
      _refused,
    );
    return SignInPoll.granted(r['access_token'] as String);
  }
}

