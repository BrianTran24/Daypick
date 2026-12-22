// The one place that talks HTTP to GitHub. Every response is checked before use.
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/errors.dart';
import '../../core/json.dart';

const githubApi = 'https://api.github.com';

const _statusProblems = {
  401: Problem.yourGithubSignInHasExpired,
  403: Problem.githubDeniedAccessCheckPermissionsOrganization,
  404: Problem.repositoryNotFoundOrYouDon,
  409: Problem.theRepositoryIsnTInitializedOr,
  422: Problem.theRepositoryHasBeenUpdatedOr,
  429: Problem.tooManyGithubRequestsTryAgain,
};

/// Sends one request and returns the decoded JSON body (null for 204, or for 404 when [missing]).
Future<dynamic> sendRequest(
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
    throw AppError(Problem.unableToReachGithubCheckYour);
  }
  if (res.statusCode == 404 && missing) return null;
  if (res.statusCode < 200 || res.statusCode > 299) {
    final known = _statusProblems[res.statusCode];
    throw known != null ? AppError(known) : AppError(Problem.githubRequestFailedHttp, '${res.statusCode}');
  }
  if (res.statusCode == 204 || res.body.isEmpty) return null;
  return decodeJson(utf8.decode(res.bodyBytes));
}

/// The REST API with the signed-in user's token.
class GitHubApi {
  GitHubApi(String? token, this.client) : token = token ?? '' {
    check(this.token.isNotEmpty, Problem.signInToGithubFirst);
  }

  final String token;
  final http.Client client;

  Future<dynamic> call(String path, {String method = 'GET', Object? body, bool missing = false}) => sendRequest(
        client,
        githubApi + path,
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

  /// Every page of a list endpoint, up to 10,000 entries.
  Future<List> list(String path) async {
    final all = [];
    for (var i = 1; i <= 100; i++) {
      final batch = await call('$path${path.contains('?') ? '&' : '?'}per_page=100&page=$i');
      check(batch is List);
      all.addAll(batch);
      if (batch.length < 100) return all;
    }
    throw AppError(Problem.theListIsTooLongManage);
  }
}
